// ============================================================================
//  sdm_core — 5th-order multibit sigma-delta modulator (AK4499EX MBD path)
//
//  Bit-exact hardware twin of sdm_golden_model.py (golden_vectors.txt).
//  Structure (error feedback, cascade of sections, b0 = 1 in every section):
//      f  = s1[0] + s1[1] + s1[2]
//      y  = x_in + f
//      k  = clip( round_half_up(y / 2^22), -63 .. +63 )
//      e  = (k << 22) - y
//      u  = e
//      for i = 0..2:
//          o      = u + s1[i]
//          s1[i] <= (B1[i]*u + 2^13) >>> 14  -  (A1[i]*o + 2^13) >>> 14  + s2[i]
//          s2[i] <= (B2[i]*u + 2^13) >>> 14  -  (A2[i]*o + 2^13) >>> 14
//          u      = o
//      clamp s1[i], s2[i] to +-2 LSB = +-8388608
//  All shifts are arithmetic; rounding constant = 2^(FRAC_C-1) = 8192, matching Python.
//
//  Fixed point: FRAC_S = 22 (states/input/output in LSB units of 1 DAC step),
//               FRAC_C = 14 (coefficients Q3.14).
//  One sample per clk, latency 1 (k_out/out_valid registered).
//  Reset: synchronous, active high, clears states and pipeline.
// ============================================================================
`default_nettype none
`timescale 1ns/1ps

module sdm_core (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [28:0] x_in,      // x * 63 * 2^22 (LSB units), signed
    output reg  signed [7:0]  k_out,     // -63..+63
    output reg                out_valid
);

    // ---- final coefficients, Q3.14 (SPEC §4.1) ----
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

    // ---- state registers (25-bit: clamp value +8388608 must be representable) ----
    reg signed [24:0] s1_0, s1_1, s1_2;
    reg signed [24:0] s2_0, s2_1, s2_2;

    // ---- combinational datapath ----
    // f: sum of first states (26..27 bits), y: x + f (30 bits + headroom)
    wire signed [26:0] f  = s1_0 + s1_1 + s1_2;
    wire signed [29:0] y  = x_in + f;
    wire signed [30:0] yr = y + 31'sd2097152;          // + 2^21 (round half up)
    wire signed [31:0] kf = yr >>> 22;

    wire signed [7:0] k = (kf > 32'sd63)  ? 8'sd63 :
                          (kf < -32'sd63) ? -8'sd63 : kf[7:0];

    wire signed [29:0] v  = {k, 22'b0};               // k << 22, sign-correct in 30 bits
    wire signed [30:0] ef = v - y;
    wire signed [26:0] e  = ef[26:0];                  // |e| fits 27 bits by design (see SPEC §4.3)

    // section 0 (first order)
    wire signed [26:0] s1_0_se = {{2{s1_0[24]}}, s1_0};      // signed: keeps the expression signed
    wire signed [31:0] s2_0_se = {{7{s2_0[24]}}, s2_0};
    wire signed [26:0] u0 = e;
    wire signed [26:0] o0 = u0 + s1_0_se;
    wire signed [43:0] P_B1_0 = $signed(B1_0) * $signed({{17{u0[26]}}, u0});
    wire signed [43:0] P_A1_0 = $signed(A1_0) * $signed({{17{o0[26]}}, o0});
    wire signed [29:0] T_B1_0 = (P_B1_0 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_0 = (P_A1_0 + 44'sd8192) >>> 14;
    wire signed [31:0] s1_0_nx = T_B1_0 - T_A1_0 + s2_0_se;

    // section 1 (biquad)
    wire signed [26:0] s1_1_se = {{2{s1_1[24]}}, s1_1};
    wire signed [31:0] s2_1_se = {{7{s2_1[24]}}, s2_1};
    wire signed [26:0] u1 = o0;
    wire signed [26:0] o1 = u1 + s1_1_se;
    wire signed [43:0] P_B1_1 = $signed(B1_1) * $signed({{17{u1[26]}}, u1});
    wire signed [43:0] P_A1_1 = $signed(A1_1) * $signed({{17{o1[26]}}, o1});
    wire signed [43:0] P_B2_1 = $signed(B2_1) * $signed({{17{u1[26]}}, u1});
    wire signed [43:0] P_A2_1 = $signed(A2_1) * $signed({{17{o1[26]}}, o1});
    wire signed [29:0] T_B1_1 = (P_B1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_1 = (P_A1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_1 = (P_B2_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_1 = (P_A2_1 + 44'sd8192) >>> 14;
    wire signed [31:0] s1_1_nx = T_B1_1 - T_A1_1 + s2_1_se;
    wire signed [31:0] s2_1_nx = T_B2_1 - T_A2_1;

    // section 2 (biquad)
    wire signed [26:0] s1_2_se = {{2{s1_2[24]}}, s1_2};
    wire signed [31:0] s2_2_se = {{7{s2_2[24]}}, s2_2};
    wire signed [26:0] u2 = o1;
    wire signed [26:0] o2 = u2 + s1_2_se;
    wire signed [43:0] P_B1_2 = $signed(B1_2) * $signed({{17{u2[26]}}, u2});
    wire signed [43:0] P_A1_2 = $signed(A1_2) * $signed({{17{o2[26]}}, o2});
    wire signed [43:0] P_B2_2 = $signed(B2_2) * $signed({{17{u2[26]}}, u2});
    wire signed [43:0] P_A2_2 = $signed(A2_2) * $signed({{17{o2[26]}}, o2});
    wire signed [29:0] T_B1_2 = (P_B1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_2 = (P_A1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_2 = (P_B2_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_2 = (P_A2_2 + 44'sd8192) >>> 14;
    wire signed [31:0] s1_2_nx = T_B1_2 - T_A1_2 + s2_2_se;
    wire signed [31:0] s2_2_nx = T_B2_2 - T_A2_2;

    // clamp helper: saturate a 32-bit signed value to +-CLAMP_S
    function signed [24:0] sat;
        input signed [31:0] v;
        begin
            if (v > 32'sd8388608)       sat = CLAMP_S;
            else if (v < -32'sd8388608) sat = -CLAMP_S;
            else                        sat = v[24:0];
        end
    endfunction

    wire signed [24:0] s1_0_c = sat(s1_0_nx);
    wire signed [24:0] s1_1_c = sat(s1_1_nx);
    wire signed [24:0] s1_2_c = sat(s1_2_nx);
    wire signed [24:0] s2_1_c = sat(s2_1_nx);
    wire signed [24:0] s2_2_c = sat(s2_2_nx);

    always @(posedge clk) begin
        if (rst) begin
            s1_0 <= 25'sd0; s1_1 <= 25'sd0; s1_2 <= 25'sd0;
            s2_0 <= 25'sd0; s2_1 <= 25'sd0; s2_2 <= 25'sd0;
            k_out <= 8'sd0;
            out_valid <= 1'b0;
        end else begin
            if (in_valid) begin
                s1_0 <= s1_0_c;
                s1_1 <= s1_1_c;
                s1_2 <= s1_2_c;
                s2_0 <= 25'sd0;             // section 0 is first order: B2 = A2 = 0
                s2_1 <= s2_1_c;
                s2_2 <= s2_2_c;
                k_out <= k;
            end
            out_valid <= in_valid;
        end
    end

endmodule

`default_nettype wire
