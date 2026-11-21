`timescale 1ns/1ps
module tb;
  reg clk=0, rst=1; always #4.43 clk=~clk;
  reg iv=0, ich=0; reg signed [25:0] id=0;
  wire ov, och; wire signed [25:0] od;
  asrc_dec2 d(.clk(clk),.rst(rst),.in_valid(iv),.in_data(id),.in_ch(ich),.out_valid(ov),.out_data(od),.out_ch(och),.out_ready(1'b1));
  integer f, n; real A;
  always @(posedge clk) if (ov) $fwrite(f,"%0d %0d\n",och,od);
  initial begin
    f=$fopen(`OUT,"w"); A=0.5*33554431.0;
    repeat(5) @(posedge clk); rst<=0; repeat(5) @(posedge clk);
    for (n=0;n<4000;n=n+1) begin
      @(posedge clk); iv<=1; ich<=0; id<=$rtoi(A*$sin(6.283185307179586*`F*n/`FS));
      @(posedge clk); iv<=0;
      repeat(20) @(posedge clk);
      @(posedge clk); iv<=1; ich<=1; id<=$rtoi(A*$sin(6.283185307179586*`F*n/`FS));
      @(posedge clk); iv<=0;
      repeat(`P-24) @(posedge clk);
    end
    $fclose(f); $finish;
  end
endmodule
