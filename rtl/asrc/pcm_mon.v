// ============================================================================
//  pcm_mon — PCM5102A monitor path: stereo CIC32 output (176.4 kHz) -> HB63
//  -> 88.2 kHz -> HB191 -> 44.1 kHz on ONE 27x18 multiplier.
//
//  Why one multiplier: the fade multiply was folded into interp_cascade stage 0
//  (commit 4362043), which freed DSP 28. A separate module per filter would need
//  two DSPs and does not fit, so both filters and both channels share one MAC
//  engine fed by a job queue (the asrc_hb3s pattern).
//
//  Coefficient format: Q1.27 on the 27-bit side of the multiplier, the 26-bit
//  sample split on the 18-bit side (s = s[26:9]*512 + s[8:0], both exact), so
//  the product is exact and no coefficient precision is lost. Keeping the
//  coefficient on the 18-bit side truncates it silently (hb_dec1.v DC test gave
//  0.5x) - that is why hb_dec_coef.v is Q1.27 and not Q1.17.
//
//  Jobs (each anchored to the address of the newest sample of its window, so a
//  queued job still sees the correct samples):
//    every 2nd accepted input sample of a channel -> HB63 job,  p = addr of x[n]
//    every 2nd HB63 output of a channel          -> HB191 job, p = addr of u[m]
//  Per job: centre read + 16/48 folded MACs at 5 clk + drain + round + saturate.
//  Worst case ~836 clk per 44.1 kHz tick (2560 clk, 33%); the engine is idle
//  the rest of the time.
//
//  Arithmetic: y = (acc + 2^26) >>> 27, with the centre 0.5*x[n-(L-1)/2] added ONCE per
//  job as x_centre<<26 plus sum_k c[k]*(x[n-2k] + x[n-L+1+2k]); 2^26 is the rounding half.
//  DC gain is exactly 1 - the DC test is bit-exact (tb_pcm_mon.v).
//
//  Output is PAIRED: one strobe per tick carrying both channels, so the I2S
//  frame never mixes samples from different ticks (L/R outputs of one tick can
//  be several hundred clocks apart when a job queue is busy).
//
//  History is zero-filled after reset (S_CLR, 512 clk): no X in simulation and
//  no stale audio in hardware (asrc_hb3s lesson).  Inputs arriving during that
//  window are ignored (the monitor starts from silence).
// ============================================================================
`default_nettype none

module pcm_mon (
    input  wire               clk,
    input  wire               rst,           // synchronous, active high
    input  wire               in_valid,      // 176.4 kHz strobe
    input  wire               in_ch,         // 0 = L, 1 = R
    input  wire signed [23:0] in_data,
    output reg                out_valid,     // one 44.1 kHz strobe per tick, both channels
    output reg  signed [23:0] out_l,
    output reg  signed [23:0] out_r,
    output reg                err            // job queue overflow (sticky, never in practice)
);
    localparam integer K63  = 16;            // folded MACs, L = 63
    localparam integer K191 = 48;            // folded MACs, L = 191

    localparam [3:0] S_CLR = 4'd0, S_IDLE = 4'd1, S_RC = 4'd2, S_RA = 4'd3,
                     S_RB = 4'd4, S_SUM = 4'd5, S_P0 = 4'd6, S_P1 = 4'd7,
                     S_DR = 4'd8, S_RND = 4'd9, S_SAT = 4'd10, S_EV = 4'd11;

    localparam signed [59:0] YMAX = 60'sd33554431;     // 26-bit
    localparam signed [59:0] YMIN = -60'sd33554432;

    // ---------------- engine state (declared before first use: iverilog) --
    reg [3:0]  st;
    reg [9:0]  clr;
    reg        kind_r, ch_r;
    reg [7:0]  p_r;
    reg [5:0]  j;
    reg        cnt63_0, cnt63_1, cnt191_0, cnt191_1;
    reg [1:0]  dr;

    // ---------------- history: two banks per filter (L / R) --------------
    reg signed [25:0] m63  [0:255];          // {ch, 7-bit}
    reg signed [25:0] m191 [0:511];          // {ch, 8-bit}
    reg [6:0]  wp63_0, wp63_1;
    reg [7:0]  wp191_0, wp191_1;
    wire [6:0] wp63  = in_ch ? wp63_1 : wp63_0;
    wire [7:0] wp191 = ch_r ? wp191_1 : wp191_0;

    // ---------------- job queue: {kind, ch, p[7:0]} ----------------------
    reg [9:0] q_mem [0:7];
    reg [2:0] q_wr, q_rd;
    reg [3:0] q_cnt;

    reg signed [26:0] rdq;
    reg signed [26:0] r63, r191;
    reg signed [26:0] a_r, xc_r, s_r, c_r;
    reg signed [26:0] opa;                   // DSP 27-bit side: coefficient
    reg signed [17:0] opb;                   // DSP 18-bit side: sample part
    reg signed [44:0] prod;
    reg signed [59:0] acc;
    reg signed [59:0] rnd_r;
    reg signed [25:0] y26_r;
    reg [1:0] t1, t2;                        // 0 none, 1 low, 2 high, 3 centre
    reg [1:0] pp;                            // channels already produced this tick
    reg signed [23:0] hl, hr;

    // ---------------- addresses (wrap by truncation: mod 128 / mod 256) --
    wire [6:0] j2_7  = {j[4:0], 1'b0};
    wire [6:0] a63   = p_r[6:0] - j2_7;                 // x[n-2j]
    wire [6:0] b63   = p_r[6:0] - 7'd62 + j2_7;         // x[n-62+2j]
    wire [6:0] c63   = p_r[6:0] - 7'd31;                // x[n-31] centre
    wire [7:0] j2_8  = {j[5:0], 1'b0};
    wire [7:0] a191  = p_r[7:0] - j2_8;
    wire [7:0] b191  = p_r[7:0] - 8'd190 + j2_8;
    wire [7:0] c191  = p_r[7:0] - 8'd95;
    wire [6:0] ra63  = (st == S_RC) ? c63  : (st == S_RB) ? b63  : a63;
    wire [7:0] ra191 = (st == S_RC) ? c191 : (st == S_RB) ? b191 : a191;

    // ---------------- reads: one registered port per RAM ----------------
    always @(posedge clk) begin
        r63  <= m63 [{ch_r, ra63}];
        r191 <= m191[{ch_r, ra191}];
    end
    always @(*) rdq = kind_r ? r191 : r63;

    // ---------------- coefficient ROM (registered read, BSRAM) ----------------
    wire signed [26:0] coef_v;
    hb_dec_coef rom (.clk(clk), .sel(kind_r), .i(j), .c(coef_v));

    // ---------------- events ----------------
    wire signed [25:0] x_in = {{2{in_data[23]}}, in_data};
    wire in_acc = in_valid && (st != S_CLR);
    wire ev63   = in_acc && (in_ch ? cnt63_1 : cnt63_0);
    wire ev191  = (st == S_EV) && !kind_r && (ch_r ? cnt191_1 : cnt191_0);
    wire [1:0] npush = {1'b0, ev63} + {1'b0, ev191};
    wire       pop   = (st == S_IDLE) && (q_cnt != 4'd0);
    wire       wr191 = (st == S_EV) && !kind_r;

    // ---------------- history writes ----------------
    always @(posedge clk) begin
        if (st == S_CLR)       m63 [{clr[7], clr[6:0]}] <= 26'sd0;
        else if (in_acc)       m63 [{in_ch, wp63}] <= x_in;
    end
    always @(posedge clk) begin
        if (st == S_CLR)       m191[clr[8:0]] <= 26'sd0;
        else if (wr191)        m191[{ch_r, wp191}] <= y26_r;
    end

    // ---------------- MAC tail (always running) ----------------
    wire signed [17:0] s_lo = {9'b0, s_r[8:0]};
    wire signed [17:0] s_hi = s_r[26:9];
    wire signed [59:0] term = (t2 == 2'd2) ? {{6{prod[44]}}, prod, 9'b0} :
                              (t2 == 2'd3) ? ({{33{xc_r[26]}}, xc_r} <<< 26) :
                              (t2 == 2'd1) ? {{15{prod[44]}}, prod} : 60'sd0;
    wire signed [59:0] rnd_w  = (acc + 60'sd67108864) >>> 27;
    wire signed [25:0] y26_w  = (rnd_w > YMAX)  ? 26'sd33554431 :
                                (rnd_w < YMIN)  ? -26'sd33554432 : rnd_w[25:0];
    wire signed [23:0] y24    = (y26_r > 26'sd8388607)  ? 24'sd8388607 :
                                (y26_r < -26'sd8388608) ? -24'sd8388608 : y26_r[23:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= S_CLR; clr <= 10'd0; j <= 6'd0; dr <= 2'd0;
            q_wr <= 3'd0; q_rd <= 3'd0; q_cnt <= 4'd0; err <= 1'b0;
            kind_r <= 1'b0; ch_r <= 1'b0; p_r <= 8'd0;
            wp63_0 <= 7'd0; wp63_1 <= 7'd0; wp191_0 <= 8'd0; wp191_1 <= 8'd0;
            cnt63_0 <= 1'b0; cnt63_1 <= 1'b0; cnt191_0 <= 1'b0; cnt191_1 <= 1'b0;
            a_r <= 27'sd0; xc_r <= 27'sd0; s_r <= 27'sd0; c_r <= 27'sd0;
            opa <= 27'sd0; opb <= 18'sd0; prod <= 45'sd0; acc <= 60'sd0;
            rnd_r <= 60'sd0; y26_r <= 26'sd0; t1 <= 2'd0; t2 <= 2'd0;
            pp <= 2'd0; hl <= 24'sd0; hr <= 24'sd0;
            out_valid <= 1'b0; out_l <= 24'sd0; out_r <= 24'sd0;
        end else begin
            // tail: issue -> product -> accumulate, one term per clock
            prod <= opa * opb;
            t2   <= t1;
            if (t2 != 2'd0) acc <= acc + term;

            out_valid <= 1'b0;
            t1        <= 2'd0;

            // queue / pointer / parity bookkeeping (same block: one driver per reg)
            if (ev63)  q_mem[q_wr]                 <= {1'b0, in_ch, 1'b0, wp63};
            if (ev191) q_mem[q_wr + {2'b0, ev63}]  <= {1'b1, ch_r, wp191};
            if (pop)   q_rd <= q_rd + 3'd1;
            q_wr  <= q_wr + {1'b0, npush};
            q_cnt <= q_cnt + {2'b0, npush} - {3'b0, pop};
            if ((q_cnt == 4'd8) && (npush != 2'd0)) err <= 1'b1;
            if (in_acc) begin
                if (in_ch) begin wp63_1 <= wp63_1 + 7'd1; cnt63_1 <= ~cnt63_1; end
                else       begin wp63_0 <= wp63_0 + 7'd1; cnt63_0 <= ~cnt63_0; end
            end
            if (wr191) begin
                if (ch_r)  begin wp191_1 <= wp191_1 + 8'd1; cnt191_1 <= ~cnt191_1; end
                else       begin wp191_0 <= wp191_0 + 8'd1; cnt191_0 <= ~cnt191_0; end
            end

            case (st)
            S_CLR: begin
                clr <= clr + 10'd1;
                if (clr == 10'd511) st <= S_IDLE;
            end
            S_IDLE: if (pop) begin
                kind_r <= q_mem[q_rd][9];
                ch_r   <= q_mem[q_rd][8];
                p_r    <= q_mem[q_rd][7:0];
                j      <= 6'd0;
                acc    <= 60'sd0;
                st     <= S_RC;
            end
            S_RC:  st <= S_RA;                               // centre address out
            S_RA:  begin                                     // j==0 only: centre term
                if (j == 6'd0) begin xc_r <= rdq; t1 <= 2'd3; end
                st <= S_RB;
            end
            S_RB:  begin a_r <= rdq; c_r <= coef_v; st <= S_SUM; end
            S_SUM: begin s_r <= a_r + rdq; st <= S_P0; end
            S_P0:  begin opa <= c_r; opb <= s_lo; t1 <= 2'd1; st <= S_P1; end
            S_P1:  begin
                opa <= c_r; opb <= s_hi; t1 <= 2'd2;
                if (j == (kind_r ? K191 - 1 : K63 - 1)) begin dr <= 2'd0; st <= S_DR; end
                else begin j <= j + 6'd1; st <= S_RA; end
            end
            S_DR:  begin
                if (dr == 2'd2) st <= S_RND;
                dr <= dr + 2'd1;
            end
            S_RND: begin rnd_r <= rnd_w; st <= S_SAT; end
            S_SAT: begin y26_r <= y26_w; st <= S_EV; end
            S_EV: begin
                if (kind_r) begin                            // HB191 -> 44.1 kHz output
                    if (ch_r) begin
                        hr <= y24;
                        if (pp[0]) begin
                            out_l <= hl; out_r <= y24; out_valid <= 1'b1; pp <= 2'd0;
                        end else pp[1] <= 1'b1;
                    end else begin
                        hl <= y24;
                        if (pp[1]) begin
                            out_l <= y24; out_r <= hr; out_valid <= 1'b1; pp <= 2'd0;
                        end else pp[0] <= 1'b1;
                    end
                end
                st <= S_IDLE;
            end
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
