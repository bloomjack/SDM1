`timescale 1ns/1ps
// Self-checking asrc_top tb (verifier): golden/resample_x.txt -> asrc_top -> compare every
// output (mu, d0..d5, y; n modulo 2^32 relative to OFS) with golden/resample_trace.txt.
//   iverilog -g2012 [-DOFS=4294966296] -o t.vvp tb_asrc_top_chk.v asrc_top.v asrc_hb.v ...
`ifndef OFS
`define OFS 0
`endif
module tb_asrc_top_chk;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid, dbg_dense; wire signed [25:0] out_data;
  localparam [45:0] R = 46'd19147957599364;   // 16*48/44.1*2^40 (golden header)
  asrc_top #(.OFS(`OFS)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ready(in_ready),
    .R(R), .out_data(out_data), .out_valid(out_valid), .dbg_dense(dbg_dense));
  integer fi, fg, r, xi, n=0, err=0, gn, gmu, g0, g1, g2, g3, g4, g5, gy, ngold=0;
  reg [8*200:1] line;
  wire [31:0] nrel = dut.dbg_n - `OFS;                   // modulo 2^32
  initial begin
    fi = $fopen("golden/resample_x.txt", "r"); fg = $fopen("golden/resample_trace.txt", "r");
    if (fi == 0 || fg == 0) begin $display("ERROR: golden files missing"); $finish; end
    r = $fgets(line, fg);                                   // header
    repeat (4) @(posedge clk); @(negedge clk); rst = 0;
    while (!$feof(fi)) begin
      r = $fscanf(fi, "%d\n", xi);
      if (r == 1) begin while (!in_ready) @(negedge clk); in_data = xi[25:0]; in_valid = 1; @(negedge clk); in_valid = 0; end
    end
    repeat (200000) @(negedge clk);
    $display("asrc_top OFS=%0d: outputs=%0d errors=%0d", `OFS, n, err);
    $display("RESULT: %s", (err == 0 && n == 368) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (out_valid) begin
    r = $fscanf(fg, "%d %d %d %d %d %d %d %d %d\n", gn, gmu, g0, g1, g2, g3, g4, g5, gy);
    if (r != 9 || nrel !== gn[31:0] || dut.dbg_mu !== gmu[23:0] ||
        dut.dbg_w[0] !== g0[25:0] || dut.dbg_w[1] !== g1[25:0] || dut.dbg_w[2] !== g2[25:0] ||
        dut.dbg_w[3] !== g3[25:0] || dut.dbg_w[4] !== g4[25:0] || dut.dbg_w[5] !== g5[25:0] || out_data !== gy[25:0]) begin
      err = err + 1;
      if (err <= 5) $display("MISMATCH out #%0d: n=%0d mu=%0d y=%0d | golden n=%0d mu=%0d y=%0d", n, nrel, dut.dbg_mu, out_data, gn, gmu, gy);
    end
    n = n + 1;
  end
endmodule
