`timescale 1ns/1ps
// asrc_hb rev B self-check: golden/hb<ST>_in.txt -> asrc_hb -> compare golden/hb<ST>_out.txt
`ifndef ST
`define ST 2
`endif
module tb_asrc_hb;
  localparam integer L  = (`ST==1) ? 100 : (`ST==2) ? 18 : 14;
  localparam integer AW = (`ST==1) ? 6   : (`ST==2) ? 4  : 3;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 1, in_valid = 0;
  reg signed [25:0] in_data = 0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  reg out_ready = 1;
`ifdef BP
  always @(posedge clk) out_ready <= ($random & 3) != 0;   // back-pressure 25 %
`endif
  wire [AW-1:0] ca; wire signed [26:0] cd;
  asrc_hb #(.L(L), .AW(AW)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ready(in_ready), .out_valid(out_valid), .out_data(out_data), .out_ready(out_ready),
    .caddr(ca), .coef(cd));
  generate if (`ST==1) begin : g1 asrc_coef_1 rom(.addr(ca), .data(cd)); end
  else if (`ST==2) begin : g2 asrc_coef_2 rom(.addr(ca), .data(cd)); end
  else begin : g3 asrc_coef_3 rom(.addr(ca), .data(cd)); end endgenerate
  integer fi, fo, r, n_out = 0, err = 0, xi, yi, nin = 0;
  initial begin
    fi = $fopen(`GIN, "r"); fo = $fopen(`GOUT, "r");
    if (fi == 0 || fo == 0) begin $display("ERROR: golden files missing"); $finish; end
    repeat (4) @(posedge clk); @(negedge clk); rst = 0;
    while (!$feof(fi)) begin
      r = $fscanf(fi, "%d\n", xi);
      if (r == 1) begin
        while (!in_ready) @(negedge clk);
        in_data = xi[25:0]; in_valid = 1; nin = nin + 1;
        @(negedge clk); in_valid = 0;
      end
    end
    while (n_out < 2*nin) @(negedge clk);
    $display("asrc_hb ST%0d (L=%0d): inputs=%0d outputs=%0d errors=%0d", `ST, L, nin, n_out, err);
    $display("RESULT: %s", (err == 0 && n_out == 2*nin) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (!rst && out_valid && out_ready) begin
    r = $fscanf(fo, "%d\n", yi);
    if (out_data !== yi[25:0]) begin err = err + 1; if (err <= 5) $display("MISMATCH #%0d got %0d exp %0d", n_out, out_data, yi); end
    n_out = n_out + 1;
  end
endmodule
