`timescale 1ns/1ps
module tb_asrc_top;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid, dbg_dense;
  wire signed [25:0] out_data;
  localparam [45:0] R = 46'd19147957599364;   // 16*48/44.1*2^40 (golden header)
  asrc_top dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ready(in_ready),
    .R(R), .out_data(out_data), .out_valid(out_valid), .dbg_dense(dbg_dense));
  integer fi, fo, r, xi, n=0, nd=0;
  initial begin
    fi = $fopen("golden/resample_x.txt", "r");
    fo = $fopen("asrc_top_dump.txt", "w");
    if (fi == 0) begin $display("ERROR: no input file"); $finish; end
    repeat (4) @(posedge clk); @(negedge clk); rst = 0;
    while (!$feof(fi)) begin
      r = $fscanf(fi, "%d\n", xi);
      if (r == 1) begin
        while (!in_ready) @(negedge clk);
        in_data = xi[25:0]; in_valid = 1;
        @(negedge clk); in_valid = 0;
      end
    end
    repeat (200000) @(negedge clk);
    $fclose(fo);
    $display("asrc_top: outputs=%0d dense=%0d W=%0d phi=%0d", n, nd, dut.W, dut.phi);
    $finish;
  end
  always @(posedge clk) if (dbg_dense) nd = nd + 1;
  always @(negedge clk) if (out_valid) begin
    $fwrite(fo, "%0d %0d %0d %0d %0d %0d %0d %0d %0d\n",
      dut.dbg_n, dut.dbg_mu, dut.dbg_w[0], dut.dbg_w[1], dut.dbg_w[2], dut.dbg_w[3], dut.dbg_w[4], dut.dbg_w[5], out_data);
    n = n + 1;
  end
endmodule
