// ============================================================================
//  asrc_hb255 — decimating halfband 88.2 kHz -> 44.1 kHz, L=255, 64 folded MACs.
//
//  Engine derived from the former monitor halfband (removed), proven bit-exact: ONE 27x18 multiplier, the
//  coefficient Q1.27 on the 27-bit side, the 26-bit sample split on the 18-bit
//  side (s = s[26:9]*512 + s[8:0], both exact), two products per MAC (S_P0/S_P1),
//  the centre 0.5*x[n-127] added once per job as x_centre<<26.
//
//  y = (sum_k c[k]*(x[n-2k] + x[n-254+2k]) + 0.5*x[n-127] + 2^26) >>> 27
//  DC gain exactly 1 (tb_asrc_hb255.v checks it bit-exactly).
//
//  Job trigger: every 2nd accepted input of a channel; the job is anchored at the
//  address p of that newest sample, so a queued job still reads the right window.
//  The history is a 256-deep ring per channel (L=255 fits), channel = top bit.
//  Output: one 44.1 kHz strobe per channel (pairing into L/R is done by the user).
//
//  Per job: 64 MACs x 5 clk + drain/round/event ~= 330 clk; a job arrives every
//  2560 clk per channel (88.2 kHz), so one job at a time is enough.
// ============================================================================
`default_nettype none

module asrc_hb255 (
    input  wire               clk,
    input  wire               rst,           // synchronous, active high
    input  wire               in_valid,      // 88.2 kHz strobe
    input  wire               in_ch,         // 0 = L, 1 = R
    input  wire signed [25:0] in_data,
    output reg                out_valid,     // 44.1 kHz strobe
    output reg                out_ch,
    output reg  signed [25:0] out_data,
    output reg                err            // job queue overflow (should never happen)
);
    localparam integer K = 64;               // folded MACs, L = 255

    localparam [3:0] S_CLR = 4'd0, S_IDLE = 4'd1, S_RC = 4'd2, S_RA = 4'd3,
                     S_RB = 4'd4, S_SUM = 4'd5, S_P0 = 4'd6, S_P1 = 4'd7,
                     S_DR = 4'd8, S_RND = 4'd9, S_SAT = 4'd10, S_EV = 4'd11;

    localparam signed [59:0] YMAX = 60'sd33554431;     // 26-bit
    localparam signed [59:0] YMIN = -60'sd33554432;

    reg [3:0]  st;
    reg [8:0]  clr;
    reg        ch_r;
    reg [7:0]  p_r;
    reg [5:0]  j;
    reg        cnt_0, cnt_1;
    reg [1:0]  dr;

    // ---------------- history: 256 per bank, channel = top address bit ------
    reg signed [25:0] m [0:511];
    reg [7:0] wp_0, wp_1;
    wire [7:0] wp = in_ch ? wp_1 : wp_0;

    // ---------------- job queue: {ch, p} ------------------------------------
    reg [8:0] q_mem [0:7];
    reg [2:0] q_wr, q_rd;
    reg [3:0] q_cnt;

    reg signed [26:0] rdq;
    reg signed [26:0] a_r, xc_r, s_r, c_r;
    reg signed [26:0] opa;                   // DSP 27-bit side: coefficient
    reg signed [17:0] opb;                   // DSP 18-bit side: sample part
    reg signed [44:0] prod;
    reg signed [59:0] acc;
    reg signed [59:0] rnd_r;
    reg signed [25:0] y26_r;
    reg [1:0] t1, t2;                        // 0 none, 1 low, 2 high, 3 centre

    // ---------------- addresses (wrap by truncation: mod 256) ---------------
    wire [7:0] j2  = {j[5:0], 1'b0};
    wire [7:0] a   = p_r - j2;               // x[n-2j]
    wire [7:0] b   = p_r - 8'd254 + j2;      // x[n-254+2j]
    wire [7:0] c   = p_r - 8'd127;           // x[n-127] centre
    wire [7:0] ra  = (st == S_RC) ? c : (st == S_RB) ? b : a;

    // ---------------- read port ---------------------------------------------
    always @(posedge clk) rdq <= m[{ch_r, ra}];

    // ---------------- coefficient ROM (combinational, 64 entries) -----------
    wire signed [26:0] coef_v;
    hb255_coef rom (.i(j), .c(coef_v));

    // ---------------- events -------------------------------------------------
    wire signed [25:0] x_in = in_data;
    wire in_acc = in_valid && (st != S_CLR);
    wire ev     = in_acc && (in_ch ? cnt_1 : cnt_0);
    wire pop    = (st == S_IDLE) && (q_cnt != 4'd0);

    // ---------------- history write -----------------------------------------
    always @(posedge clk) begin
        if (st == S_CLR) m[clr] <= 26'sd0;
        else if (in_acc) m[{in_ch, wp}] <= x_in;
    end

    // ---------------- MAC tail (always running) -----------------------------
    wire signed [17:0] s_lo = {9'b0, s_r[8:0]};
    wire signed [17:0] s_hi = s_r[26:9];
    wire signed [59:0] term = (t2 == 2'd2) ? {{6{prod[44]}}, prod, 9'b0} :
                              (t2 == 2'd3) ? ({{33{xc_r[26]}}, xc_r} <<< 26) :
                              (t2 == 2'd1) ? {{15{prod[44]}}, prod} : 60'sd0;
    wire signed [59:0] rnd_w = (acc + 60'sd67108864) >>> 27;
    wire signed [25:0] y26_w = (rnd_w > YMAX) ? 26'sd33554431 :
                               (rnd_w < YMIN) ? -26'sd33554432 : rnd_w[25:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= S_CLR; clr <= 9'd0; j <= 6'd0; dr <= 2'd0;
            q_wr <= 3'd0; q_rd <= 3'd0; q_cnt <= 4'd0; err <= 1'b0;
            ch_r <= 1'b0; p_r <= 8'd0;
            wp_0 <= 8'd0; wp_1 <= 8'd0;
            cnt_0 <= 1'b0; cnt_1 <= 1'b0;
            a_r <= 27'sd0; xc_r <= 27'sd0; s_r <= 27'sd0; c_r <= 27'sd0;
            opa <= 27'sd0; opb <= 18'sd0; prod <= 45'sd0; acc <= 60'sd0;
            rnd_r <= 60'sd0; y26_r <= 26'sd0; t1 <= 2'd0; t2 <= 2'd0;
            out_valid <= 1'b0; out_ch <= 1'b0; out_data <= 26'sd0;
        end else begin
            prod <= opa * opb;
            t2   <= t1;
            if (t2 != 2'd0) acc <= acc + term;

            out_valid <= 1'b0;
            t1        <= 2'd0;

            if (ev) q_mem[q_wr] <= {in_ch, wp};
            if (pop) q_rd <= q_rd + 3'd1;
            q_wr  <= q_wr + {2'b0, ev};
            q_cnt <= q_cnt + {3'b0, ev} - {3'b0, pop};
            if ((q_cnt == 4'd8) && ev) err <= 1'b1;
            if (in_acc) begin
                if (in_ch) begin wp_1 <= wp_1 + 8'd1; cnt_1 <= ~cnt_1; end
                else       begin wp_0 <= wp_0 + 8'd1; cnt_0 <= ~cnt_0; end
            end

            case (st)
            S_CLR: begin
                clr <= clr + 9'd1;
                if (clr == 9'd511) st <= S_IDLE;
            end
            S_IDLE: if (pop) begin
                ch_r <= q_mem[q_rd][8];
                p_r  <= q_mem[q_rd][7:0];
                j    <= 6'd0;
                acc  <= 60'sd0;
                st   <= S_RC;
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
                if (j == K - 1) begin dr <= 2'd0; st <= S_DR; end
                else begin j <= j + 6'd1; st <= S_RA; end
            end
            S_DR:  begin
                if (dr == 2'd2) st <= S_RND;
                dr <= dr + 2'd1;
            end
            S_RND: begin rnd_r <= rnd_w; st <= S_SAT; end
            S_SAT: begin y26_r <= y26_w; st <= S_EV; end
            S_EV:  begin
                out_data  <= y26_r;
                out_ch    <= ch_r;
                out_valid <= 1'b1;
                st <= S_IDLE;
            end
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
