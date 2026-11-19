// thin wrapper so the verifier's tb_asrc_hb (module asrc_hb) exercises rev 3
`default_nettype none
module asrc_hb #(parameter integer L = 100, parameter integer AW = 6) (
    input  wire               clk, rst, in_valid,
    input  wire signed [25:0] in_data,
    output wire               in_ready, out_valid,
    output wire signed [25:0] out_data,
    input  wire               out_ready,
    output wire [AW-1:0]      caddr,
    input  wire signed [26:0] coef);
  asrc_hb3 #(.L(L), .AW(AW)) u(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ready(in_ready), .out_valid(out_valid), .out_data(out_data), .out_ready(out_ready),
    .caddr(caddr), .coef(coef));
endmodule
`default_nettype wire
