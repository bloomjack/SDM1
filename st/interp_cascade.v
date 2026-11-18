// ============================================================================
//  interp_cascade — 7 halfband stages x2 (x128), 26-bit stereo samples
//  One shared 18x27 MAC served to all stages; stages can overlap in MAC, so a
//  priority grant serialises them. Samples carry a channel bit so the same
//  hardware interpolates L and R with per-channel histories.
// ============================================================================
`default_nettype none

module interp_cascade (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
    output wire               in_ready,
    output wire               out_valid,
    output wire               out_ch,
    output wire signed [25:0] out_data,
    input  wire               out_ready
);

    wire               v [0:7];
    wire               r [0:7];
    wire               c [0:7];
    wire signed [25:0] d [0:7];

    wire [5:0] ca0;
    wire [3:0] ca1;
    wire [2:0] ca2, ca3, ca4, ca5, ca6;
    wire signed [17:0] cd0, cd1, cd2, cd3, cd4, cd5, cd6;

    coef_rom_0 rom0 (.addr(ca0), .data(cd0));
    coef_rom_1 rom1 (.addr(ca1), .data(cd1));
    coef_rom_2 rom2 (.addr(ca2), .data(cd2));
    coef_rom_3 rom3 (.addr(ca3), .data(cd3));
    coef_rom_4 rom4 (.addr(ca4), .data(cd4));
    coef_rom_5 rom5 (.addr(ca5), .data(cd5));
    coef_rom_6 rom6 (.addr(ca6), .data(cd6));

    assign v[0] = in_valid;
    assign c[0] = in_ch;
    assign d[0] = in_data;
    assign in_ready  = r[0];
    assign out_valid = v[7];
    assign out_ch    = c[7];
    assign out_data  = d[7];
    assign r[7]      = out_ready;

    wire        m0, m1, m2, m3, m4, m5, m6;
    wire        g0, g1, g2, g3, g4, g5, g6;
    assign g0 = m0;
    assign g1 = m1 & ~m0;
    assign g2 = m2 & ~m0 & ~m1;
    assign g3 = m3 & ~m0 & ~m1 & ~m2;
    assign g4 = m4 & ~m0 & ~m1 & ~m2 & ~m3;
    assign g5 = m5 & ~m0 & ~m1 & ~m2 & ~m3 & ~m4;
    assign g6 = m6 & ~m0 & ~m1 & ~m2 & ~m3 & ~m4 & ~m5;

    wire signed [25:0] x1_0, x2_0, x1_1, x2_1, x1_2, x2_2;
    wire signed [25:0] x1_3, x2_3, x1_4, x2_4, x1_5, x2_5, x1_6, x2_6;
    wire signed [44:0] prod;

    hb_stage #(.L(100), .AW(6)) s0 (.clk(clk), .rst(rst), .in_valid(v[0]), .in_ch(c[0]), .in_data(d[0]),
        .in_ready(r[0]), .out_valid(v[1]), .out_ch(c[1]), .out_data(d[1]), .out_ready(r[1]),
        .caddr(ca0), .mac_req(m0), .mac_gnt(g0), .x1(x1_0), .x2(x2_0), .prod(prod));
    hb_stage #(.L(18), .AW(4))  s1 (.clk(clk), .rst(rst), .in_valid(v[1]), .in_ch(c[1]), .in_data(d[1]),
        .in_ready(r[1]), .out_valid(v[2]), .out_ch(c[2]), .out_data(d[2]), .out_ready(r[2]),
        .caddr(ca1), .mac_req(m1), .mac_gnt(g1), .x1(x1_1), .x2(x2_1), .prod(prod));
    hb_stage #(.L(14), .AW(3))  s2 (.clk(clk), .rst(rst), .in_valid(v[2]), .in_ch(c[2]), .in_data(d[2]),
        .in_ready(r[2]), .out_valid(v[3]), .out_ch(c[3]), .out_data(d[3]), .out_ready(r[3]),
        .caddr(ca2), .mac_req(m2), .mac_gnt(g2), .x1(x1_2), .x2(x2_2), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s3 (.clk(clk), .rst(rst), .in_valid(v[3]), .in_ch(c[3]), .in_data(d[3]),
        .in_ready(r[3]), .out_valid(v[4]), .out_ch(c[4]), .out_data(d[4]), .out_ready(r[4]),
        .caddr(ca3), .mac_req(m3), .mac_gnt(g3), .x1(x1_3), .x2(x2_3), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s4 (.clk(clk), .rst(rst), .in_valid(v[4]), .in_ch(c[4]), .in_data(d[4]),
        .in_ready(r[4]), .out_valid(v[5]), .out_ch(c[5]), .out_data(d[5]), .out_ready(r[5]),
        .caddr(ca4), .mac_req(m4), .mac_gnt(g4), .x1(x1_4), .x2(x2_4), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s5 (.clk(clk), .rst(rst), .in_valid(v[5]), .in_ch(c[5]), .in_data(d[5]),
        .in_ready(r[5]), .out_valid(v[6]), .out_ch(c[6]), .out_data(d[6]), .out_ready(r[6]),
        .caddr(ca5), .mac_req(m5), .mac_gnt(g5), .x1(x1_5), .x2(x2_5), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s6 (.clk(clk), .rst(rst), .in_valid(v[6]), .in_ch(c[6]), .in_data(d[6]),
        .in_ready(r[6]), .out_valid(v[7]), .out_ch(c[7]), .out_data(d[7]), .out_ready(r[7]),
        .caddr(ca6), .mac_req(m6), .mac_gnt(g6), .x1(x1_6), .x2(x2_6), .prod(prod));

    // ---- shared MAC operand mux (granted stage only) ----
    wire signed [25:0] x1s = g0 ? x1_0 : g1 ? x1_1 : g2 ? x1_2 : g3 ? x1_3 :
                             g4 ? x1_4 : g5 ? x1_5 : g6 ? x1_6 : 26'sd0;
    wire signed [25:0] x2s = g0 ? x2_0 : g1 ? x2_1 : g2 ? x2_2 : g3 ? x2_3 :
                             g4 ? x2_4 : g5 ? x2_5 : g6 ? x2_6 : 26'sd0;
    wire signed [17:0] cs  = g0 ? cd0 : g1 ? cd1 : g2 ? cd2 : g3 ? cd3 :
                             g4 ? cd4 : g5 ? cd5 : g6 ? cd6 : 18'sd0;

    assign prod = cs * (x1s + x2s);          // 18 x 27 -> 45 bit

endmodule

`default_nettype wire
