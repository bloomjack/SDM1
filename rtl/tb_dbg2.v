`timescale 1ns/1ps
module tb_dbg2;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  interp_cascade dut(.clk(clk),.rst(rst),.in_valid(in_valid),.in_ch(1'b0),.in_data(in_data),
    .in_ready(in_ready),.out_valid(out_valid),.out_ch(),.out_data(out_data),.out_ready(1'b1));
  integer i, n=0, nx=0;
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<40;i=i+1) begin
      while(!in_ready) @(negedge clk);
      in_valid=1; in_data=26'sd1000; @(negedge clk); in_valid=0;
    end
    repeat(8000) @(negedge clk);
    $display("done n=%0d xcount=%0d", n, nx);
    $finish;
  end
  always @(negedge clk) if(!rst && out_valid) begin
    n=n+1;
    if (^out_data === 1'bx) begin
      nx=nx+1;
      if (nx<6) $display("X out #%0d ch=%b st0=%0d st6=%0d", n-1, dut.c[7], dut.s0.st, dut.s6.st);
    end
    if (n>600) $finish;
  end
endmodule
