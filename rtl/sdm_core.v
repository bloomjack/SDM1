// ============================================================================
//  sdm_core — 5th-order multibit sigma-delta modulator (AK4499EX MBD path)
//
//  Bit-exact hardware twin of sdm_golden_model.py (golden_vectors.txt), now
//  evaluated as a 6-step pipeline so one sample spans several clk cycles
//  (needed at 112.896 MHz). Arithmetic, widths and rounding are unchanged.
//
//   S0: latch x, f = s1[0]+s1[1]+s1[2]
//   S1: y = x + f
//   S2: k = clip(round_half_up(y/2^22))
//   S3: e = (k<<22) - y;  o0 = e+s1[0]; o1 = o0+s1[1]; o2 = o1+s1[2]
//   S4: 10 coefficient products registered
//   S5: shifts, sums, clamp; states updated, k_out/out_valid
//
//  Fixed point: FRAC_S = 22 (states in LSB units of 1 DAC step),
//               FRAC_C = 14 (coefficients Q3.14).
//  rev C (verifier, 2026-11-18):
//   * S9 added: every multiplier gets its own operand register (DSP input
//     register), products are pure CE registers (DSP output register);
//   * no reset on pure datapath registers (states s1/s2 and k_out keep reset);
//   * latency 10 clk from in_valid to out_valid; ONE SAMPLE PER 10 CLK MAX.
//     in_valid while busy is ignored (dt_chain rev B gives 20 clk per core).
//  (rev A header said "1 sample per 6 clk" - wrong: rev A needed 9 clk.)
// ============================================================================
`default_nettype none
`timescale 1ns/1ps

module sdm_core (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [28:0] x_in,      // x * 63 * 2^22 (LSB units), signed
    output reg  signed [7:0]  k_out,     // -63..+63
    output reg                out_valid,
    output reg                ovl         // 1-clk pulse when a state would have clamped
);

    localparam signed [16:0] B1_0 = 17'sh1C000;   // -16384
    localparam signed [16:0] A1_0 = 17'sh1C99D;   // -13923
    localparam signed [16:0] B2_0 = 17'sh00000;
    localparam signed [16:0] A2_0 = 17'sh00000;

    localparam signed [16:0] B1_1 = 17'sh18003;   // -32765
    localparam signed [16:0] A1_1 = 17'sh187AD;   // -30803
    localparam signed [16:0] B2_1 = 17'sh04000;   // +16384
    localparam signed [16:0] A2_1 = 17'sh039EC;   // +14828

    localparam signed [16:0] B1_2 = 17'sh18008;   // -32760
    localparam signed [16:0] A1_2 = 17'sh19043;   // -28605
    localparam signed [16:0] B2_2 = 17'sh04000;   // +16384
    localparam signed [16:0] A2_2 = 17'sh03139;   // +12601

    localparam signed [24:0] CLAMP_S = 25'sd8388608;   // 2 LSB << 22

    // ---- state registers ----
    reg signed [24:0] s1_0, s1_1, s1_2;
    reg signed [24:0] s2_0, s2_1, s2_2;

    // ---- pipeline registers ----
    reg [3:0]          st;
    reg signed [28:0]  xr;
    reg signed [26:0]  f_r;
    reg signed [29:0]  y_r, yr_r;
    reg signed [30:0]  em;
    reg signed [7:0]   k_r;
    reg signed [26:0]  e_r, o0_r, o1_r, o2_r;
    reg signed [43:0]  PB1_0, PA1_0;
    reg signed [43:0]  PB1_1, PA1_1, PB2_1, PA2_1;
    reg signed [43:0]  PB1_2, PA1_2, PB2_2, PA2_2;
    // per-multiplier operand registers (one per DSP, absorbed as input registers)
    reg signed [26:0]  mA1_0, mB1_1, mA1_1, mA2_1, mB1_2, mA1_2, mA2_2;
    reg signed [26:0]  sh_e, sh_o0, sh_o1;

    // 44-bit sign-extended operands for the shift-only products
    wire signed [43:0] e44 = {{17{sh_e[26]}},  sh_e};
    wire signed [43:0] o0_44 = {{17{sh_o0[26]}}, sh_o0};
    wire signed [43:0] o1_44 = {{17{sh_o1[26]}}, sh_o1};

    // ---- S2: quantizer ----
    wire signed [30:0] yr = yr_r + 31'sd2097152;
    wire signed [31:0] kf = yr >>> 22;
    wire signed [7:0]  kc = (kf > 32'sd63)  ? 8'sd63 :
                            (kf < -32'sd63) ? -8'sd63 : kf[7:0];

    // ---- S3: error and section inputs ----
    wire signed [29:0]  v_r  = {k_r, 22'b0};
    wire signed [26:0]  e_c = em[26:0];
    wire signed [26:0]  s1_0_se = {{2{s1_0[24]}}, s1_0};
    wire signed [26:0]  s1_1_se = {{2{s1_1[24]}}, s1_1};
    wire signed [26:0]  s1_2_se = {{2{s1_2[24]}}, s1_2};
    wire signed [26:0]  o0_c = e_c + s1_0_se;
    wire signed [26:0]  o1_c = o0_c + s1_1_se;
    wire signed [26:0]  o2_c = o1_c + s1_2_se;

    // ---- S5: recombination ----
    wire signed [31:0] s2_0_se = {{7{s2_0[24]}}, s2_0};
    wire signed [31:0] s2_1_se = {{7{s2_1[24]}}, s2_1};
    wire signed [31:0] s2_2_se = {{7{s2_2[24]}}, s2_2};

    reg  signed [29:0] T_B1_0, T_A1_0, T_B1_1, T_A1_1, T_B2_1, T_A2_1, T_B1_2, T_A1_2, T_B2_2, T_A2_2;
    wire signed [29:0] T_B1_0_n = (PB1_0 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_0_n = (PA1_0 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B1_1_n = (PB1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_1_n = (PA1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_1_n = (PB2_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_1_n = (PA2_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B1_2_n = (PB1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_2_n = (PA1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_2_n = (PB2_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_2_n = (PA2_2 + 44'sd8192) >>> 14;

    // ---- S6/S12/S13: the state update is split over three clocks (rev H7e) ----
    // T_B1 - T_A1 + s2 + sat() + the overload compare used to be one 32-bit
    // subtract + 32-bit add + 32-bit compares in a single cycle (T_B1 -> ovl was
    // 1.49 ns in the H7e build). Arithmetic is unchanged: d = T_B1 - T_A1,
    // raw = d + s2, then sat() on the registered raw value.
    reg signed [31:0] d1_0, d1_1, d1_2, d2_1, d2_2;
    reg signed [31:0] raw1_0, raw1_1, raw1_2, raw2_1, raw2_2;
    // overload detection: a state outside [-2^23, +2^23] is what sat() clamps. Every
    // legal value has top byte 0x00 (0..8388607) or 0xFF (-8388608..-1), so an 8-bit
    // compare per state is enough and no wide comparator enters the state path.
    wire [4:0] sat_hit = {
        (raw1_0[31:24] != 8'h00) & (raw1_0[31:24] != 8'hFF),
        (raw1_1[31:24] != 8'h00) & (raw1_1[31:24] != 8'hFF),
        (raw1_2[31:24] != 8'h00) & (raw1_2[31:24] != 8'hFF),
        (raw2_1[31:24] != 8'h00) & (raw2_1[31:24] != 8'hFF),
        (raw2_2[31:24] != 8'h00) & (raw2_2[31:24] != 8'hFF)
    };

    function signed [24:0] sat;
        input signed [31:0] v;
        begin
            if (v > 32'sd8388608)       sat = CLAMP_S;
            else if (v < -32'sd8388608) sat = -CLAMP_S;
            else                        sat = v[24:0];
        end
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            s1_0 <= 25'sd0; s1_1 <= 25'sd0; s1_2 <= 25'sd0;
            s2_0 <= 25'sd0; s2_1 <= 25'sd0; s2_2 <= 25'sd0;
            st <= 4'd0;
            k_out <= 8'sd0;
            out_valid <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            ovl       <= 1'b0;
            case (st)
            4'd0: if (in_valid) begin
                xr  <= x_in;
                f_r <= s1_0 + s1_1 + s1_2;
                st  <= 4'd1;
            end
            4'd1: begin
                y_r <= xr + f_r;
                st  <= 4'd2;
            end
            4'd2: begin
                yr_r <= y_r;
                st   <= 4'd7;
            end
            4'd7: begin
                k_r <= kc;
                st  <= 4'd3;
            end
            4'd3: begin
                em <= v_r - yr_r;
                st <= 4'd8;
            end
            4'd8: begin
                e_r  <= e_c;
                o0_r <= o0_c;
                o1_r <= o1_c;
                o2_r <= o2_c;
                st   <= 4'd9;
            end
            4'd9: begin                             // operand registers, one per multiplier
                mA1_0 <= o0_r; mB1_1 <= o0_r;
                mA1_1 <= o1_r; mA2_1 <= o1_r; mB1_2 <= o1_r;
                mA1_2 <= o2_r; mA2_2 <= o2_r;
                sh_e  <= e_r;  sh_o0 <= o0_r; sh_o1 <= o1_r;
                st    <= 4'd4;
            end
            4'd4: begin
                PB1_0 <= -( e44 <<< 14);                     // B1_0 = -16384
                PA1_0 <= $signed(A1_0) * $signed({{17{mA1_0[26]}}, mA1_0});
                PB1_1 <= $signed(B1_1) * $signed({{17{mB1_1[26]}}, mB1_1});
                PA1_1 <= $signed(A1_1) * $signed({{17{mA1_1[26]}}, mA1_1});
                PB2_1 <=   o0_44 <<< 14;                       // B2_1 = +16384
                PA2_1 <= $signed(A2_1) * $signed({{17{mA2_1[26]}}, mA2_1});
                PB1_2 <= $signed(B1_2) * $signed({{17{mB1_2[26]}}, mB1_2});
                PA1_2 <= $signed(A1_2) * $signed({{17{mA1_2[26]}}, mA1_2});
                PB2_2 <=   o1_44 <<< 14;                       // B2_2 = +16384
                PA2_2 <= $signed(A2_2) * $signed({{17{mA2_2[26]}}, mA2_2});
                st <= 4'd5;
            end
            4'd5: begin
                T_B1_0 <= T_B1_0_n; T_A1_0 <= T_A1_0_n;
                T_B1_1 <= T_B1_1_n; T_A1_1 <= T_A1_1_n;
                T_B2_1 <= T_B2_1_n; T_A2_1 <= T_A2_1_n;
                T_B1_2 <= T_B1_2_n; T_A1_2 <= T_A1_2_n;
                T_B2_2 <= T_B2_2_n; T_A2_2 <= T_A2_2_n;
                st <= 4'd6;
            end
            4'd6: begin                             // registered T difference
                d1_0 <= T_B1_0 - T_A1_0;
                d1_1 <= T_B1_1 - T_A1_1;
                d1_2 <= T_B1_2 - T_A1_2;
                d2_1 <= T_B2_1 - T_A2_1;
                d2_2 <= T_B2_2 - T_A2_2;
                st   <= 4'd12;
            end
            4'd12: begin                            // registered sum with s2
                raw1_0 <= d1_0 + s2_0_se;
                raw1_1 <= d1_1 + s2_1_se;
                raw1_2 <= d1_2 + s2_2_se;
                raw2_1 <= d2_1;
                raw2_2 <= d2_2;
                st     <= 4'd13;
            end
            4'd13: begin                            // saturate + output
                s1_0 <= sat(raw1_0);
                s1_1 <= sat(raw1_1);
                s1_2 <= sat(raw1_2);
                s2_0 <= 25'sd0;             // section 0 is first order: B2 = A2 = 0
                s2_1 <= sat(raw2_1);
                s2_2 <= sat(raw2_2);
                k_out <= k_r;
                out_valid <= 1'b1;
                ovl <= |sat_hit;
                st <= 4'd0;
            end
            default: st <= 4'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
