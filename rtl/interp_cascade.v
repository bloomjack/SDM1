// ============================================================================
//  interp_cascade — 7 halfband stages x2 each (x128), 26-bit stereo samples
//  One dedicated 18x27 multiplier PER STAGE (7 DSP): the slowest stage (6) is
//  384 MACs per PCM, which fits 48.83 kHz (512 cycles/PCM) on a 25 MHz clock.
//  Samples carry a channel bit; each stage has two history banks.
// ============================================================================
`default_nettype none

module interp_cascade #(
    parameter integer SCALE0 = 1      // 1 = stage 0 applies the fade gain (dt_chain)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
    input  wire signed [17:0] gain,      // fade, applied by stage 0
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


    hb_stage #(.L(100), .AW(6), .SCALE(SCALE0)) s0 (.clk(clk), .rst(rst), .in_valid(v[0]), .in_ch(c[0]),
        .in_data(d[0]), .gain(gain),
        .in_ready(r[0]), .out_valid(v[1]), .out_ch(c[1]), .out_data(d[1]), .out_ready(r[1]),
        .caddr(ca0), .coef(cd0));
    hb_stage #(.L(18), .AW(4))  s1 (.clk(clk), .rst(rst), .in_valid(v[1]), .in_ch(c[1]), .in_data(d[1]), .gain(18'sd0),
        .in_ready(r[1]), .out_valid(v[2]), .out_ch(c[2]), .out_data(d[2]), .out_ready(r[2]),
        .caddr(ca1), .coef(cd1));
    hb_stage #(.L(14), .AW(3))  s2 (.clk(clk), .rst(rst), .in_valid(v[2]), .in_ch(c[2]), .in_data(d[2]), .gain(18'sd0),
        .in_ready(r[2]), .out_valid(v[3]), .out_ch(c[3]), .out_data(d[3]), .out_ready(r[3]),
        .caddr(ca2), .coef(cd2));
    hb_stage #(.L(12), .AW(3))  s3 (.clk(clk), .rst(rst), .in_valid(v[3]), .in_ch(c[3]), .in_data(d[3]), .gain(18'sd0),
        .in_ready(r[3]), .out_valid(v[4]), .out_ch(c[4]), .out_data(d[4]), .out_ready(r[4]),
        .caddr(ca3), .coef(cd3));
    hb_stage #(.L(12), .AW(3))  s4 (.clk(clk), .rst(rst), .in_valid(v[4]), .in_ch(c[4]), .in_data(d[4]), .gain(18'sd0),
        .in_ready(r[4]), .out_valid(v[5]), .out_ch(c[5]), .out_data(d[5]), .out_ready(r[5]),
        .caddr(ca4), .coef(cd4));
    hb_stage #(.L(12), .AW(3))  s5 (.clk(clk), .rst(rst), .in_valid(v[5]), .in_ch(c[5]), .in_data(d[5]), .gain(18'sd0),
        .in_ready(r[5]), .out_valid(v[6]), .out_ch(c[6]), .out_data(d[6]), .out_ready(r[6]),
        .caddr(ca5), .coef(cd5));
    hb_stage #(.L(12), .AW(3))  s6 (.clk(clk), .rst(rst), .in_valid(v[6]), .in_ch(c[6]), .in_data(d[6]), .gain(18'sd0),
        .in_ready(r[6]), .out_valid(v[7]), .out_ch(c[7]), .out_data(d[7]), .out_ready(r[7]),
        .caddr(ca6), .coef(cd6));


endmodule

`default_nettype wire
