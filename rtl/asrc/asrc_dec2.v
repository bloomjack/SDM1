//  asrc_dec2 — stereo 2:1 halfband decimator, RAM-based (hb3s pattern) — rev D (§6.1)
//  43-tap halfband (11 folded pairs + centre), Kaiser A=150 dB, fc=fs/4:
//  alias band (fs/2-20 kHz .. fs/2) -142.8 dB at both 192k and 176.4k, passband
//  0..20 kHz flat to 1e-6 dB; DC gain exactly 1 (2*sum(c) + centre = 2^26, T11/T12).
//  Why the change (rev C was 63 taps / 18-bit coefficients): the limit was coefficient
//  resolution (~88 dB), not length. The multiplier is 27x18, so the coefficient is Q1.26
//  on the 27-bit side and the 26-bit sample is split on the 18-bit side exactly as in
//  asrc_hb3s (s = s[26:9]*512 + s[8:0]) - the product is then exact. 11 folded MACs at
//  2 issue clocks each instead of 16 at one.
//  History: 2 banks x 64 x 26 in one BSRAM (1 write port, 1 registered read port).
//  Folded sequential MAC: 12 coefficient steps (~8 clk each) -> ~100 clk per output.
//  Emits every 2nd input word per channel, with an out_ready valid/hold handshake.
`default_nettype none

module asrc_dec2 (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    input  wire               in_ch,
    output reg                out_valid,
    output reg  signed [25:0] out_data,
    output reg                out_ch,
    input  wire               out_ready
);
    // pair coefficients c[j] = h[2j] = h[42-2j], j = 0..10; s = 21 is the centre (Q1.26)
    // (the ROM instance is below, after the declarations it needs)

    // ---------------- history RAM (SDPB) ----------------
    reg  signed [25:0] mem [0:127];
    reg  signed [25:0] rdq;
    reg         [6:0]  raddr;
    always @(posedge clk) rdq <= mem[raddr];

    reg  [5:0] wp0, wp1;
    reg        ph0, ph1;
    reg  [6:0] cnt0, cnt1;
    reg        pend0, pend1;
    reg  [5:0] base0, base1;

    // ---------------- folded MAC state / datapath (declared before use) ----------------
    localparam [3:0] S_IDLE = 4'd0, S_RA = 4'd1, S_RB = 4'd2, S_SUM = 4'd3,
                     S_ADD = 4'd4, S_P0 = 4'd5, S_P1 = 4'd6, S_DR = 4'd7,
                     S_RND = 4'd8, S_EMIT = 4'd9;

    reg  [3:0]  st;
    reg  [5:0]  s;
    reg         ch_m;
    reg  [5:0]  base_m;
    reg  signed [57:0] acc;
    reg  signed [26:0] a_r, s_r;         // sums of two 26-bit samples
    reg  signed [26:0] c_r;              // Q1.26 coefficient (27-bit side of the DSP)
    reg  signed [26:0] opa;
    reg  signed [17:0] opb;              // sample split (18-bit side)
    reg  signed [44:0] prod;
    reg         v1, h1, v2, h2;
    reg  [1:0]  dr;

    wire signed [17:0] s_lo = {9'b0, s_r[8:0]};
    wire signed [17:0] s_hi = s_r[26:9];
    wire signed [57:0] term = h2 ? {{4{prod[44]}}, prod, 9'b0} : {{13{prod[44]}}, prod};

    wire [5:0] addrA = base_m - s;              // x[base - s]      (s = 2j)
    wire [5:0] addrB = base_m + s + 6'd22;      // x[base - (42-s)] (mod 64: 64-42 = 22)
    wire signed [26:0] xs = a_r + rdq;

    // coefficient ROM (combinational case, registered into c_r before the multiply)
    wire signed [26:0] coef_v;
    dec2_coef rom (.s(s), .c(coef_v));

    wire signed [57:0] ysum = (acc + 58'sd33554432) >>> 26;
    wire signed [25:0] ysat = (ysum > 58'sd33554431) ? 26'sd33554431 :
                              (ysum < -58'sd33554432) ? -26'sd33554432 : ysum[25:0];

    wire take0 = (st == S_IDLE) && pend0;
    wire take1 = (st == S_IDLE) && !pend0 && pend1;


    always @(posedge clk) begin
        if (rst) begin
            wp0 <= 6'd0; wp1 <= 6'd0; ph0 <= 1'b0; ph1 <= 1'b0;
            cnt0 <= 7'd0; cnt1 <= 7'd0; pend0 <= 1'b0; pend1 <= 1'b0;
            base0 <= 6'd0; base1 <= 6'd0;
        end else begin
            if (in_valid) begin
                if (in_ch) begin
                    mem[{1'b1, wp1}] <= in_data;
                    wp1 <= wp1 + 6'd1;
                    if (ph1 && cnt1 >= 7'd43) begin pend1 <= 1'b1; base1 <= wp1; end
                    ph1 <= ~ph1;
                    if (cnt1 != 7'd64) cnt1 <= cnt1 + 7'd1;
                end else begin
                    mem[{1'b0, wp0}] <= in_data;
                    wp0 <= wp0 + 6'd1;
                    if (ph0 && cnt0 >= 7'd43) begin pend0 <= 1'b1; base0 <= wp0; end
                    ph0 <= ~ph0;
                    if (cnt0 != 7'd64) cnt0 <= cnt0 + 7'd1;
                end
            end
            if (take0) pend0 <= 1'b0;
            if (take1) pend1 <= 1'b0;
        end
    end

    // ---------------- MAC FSM ----------------
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; s <= 6'd0; ch_m <= 1'b0; base_m <= 6'd0;
            acc <= 58'sd0; a_r <= 27'sd0; s_r <= 27'sd0; c_r <= 27'sd0;
            opa <= 27'sd0; opb <= 18'sd0; prod <= 45'sd0;
            v1 <= 1'b0; h1 <= 1'b0; v2 <= 1'b0; h2 <= 1'b0; dr <= 2'd0;
            raddr <= 7'd0;
            out_valid <= 1'b0; out_data <= 26'sd0; out_ch <= 1'b0;
        end else begin
            out_valid <= 1'b0;

            // MAC tail: issue -> product -> accumulate, one term per clock
            prod <= opa * opb;
            v2   <= v1;
            h2   <= h1;
            if (v2) acc <= acc + term;
            v1   <= 1'b0;

            case (st)
            S_IDLE: begin
                if (pend0) begin
                    ch_m <= 1'b0; base_m <= base0; acc <= 58'sd0; s <= 6'd0; st <= S_RA;
                end else if (pend1) begin
                    ch_m <= 1'b1; base_m <= base1; acc <= 58'sd0; s <= 6'd0; st <= S_RA;
                end
            end
            // rev C (verifier 2026-11-21): the RAM read is registered (rdq = mem[raddr of
            // the previous clock]), so mem[A] is valid in S_SUM, not in S_RB.
            S_RA: begin raddr <= {ch_m, addrA}; st <= S_RB; end
            S_RB: begin                             // A in flight; issue B (not for centre)
                if (s != 6'd21) raddr <= {ch_m, addrB};
                st <= S_SUM;
            end
            S_SUM: begin                            // rdq = mem[A] = x[base - s]
                a_r <= rdq;
                c_r <= coef_v;
                st  <= S_ADD;
            end
            S_ADD: begin                            // rdq = mem[B] = x[base - 42 + s]
                if (s == 6'd21) s_r <= a_r;          // centre tap
                else            s_r <= xs;           // x[base-s] + x[base-42+s]
                st <= S_P0;
            end
            S_P0: begin opa <= c_r; opb <= s_lo; v1 <= 1'b1; h1 <= 1'b0; st <= S_P1; end
            S_P1: begin
                opa <= c_r; opb <= s_hi; v1 <= 1'b1; h1 <= 1'b1;
                if (s == 6'd21) begin dr <= 2'd0; st <= S_DR; end        // centre done
                else if (s == 6'd20) begin s <= 6'd21; st <= S_RA; end   // -> centre tap
                else begin s <= s + 6'd2; st <= S_RA; end                // 0,2,..,20
            end
            S_DR: begin
                if (dr == 2'd1) st <= S_RND;
                dr <= dr + 2'd1;
            end
            S_RND: begin
                out_data <= ysat; out_ch <= ch_m; st <= S_EMIT;
            end
            S_EMIT: begin
                if (out_ready) begin
                    out_valid <= 1'b1;              // 1-clk transfer pulse
                    st <= S_IDLE;
                end
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
