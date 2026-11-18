`timescale 1ns/1ps
module tb_pd; reg clk=0; always #4.43 clk=~clk; reg rst=1, frame=0; wire signed [23:0] err; wire done;
asrc_pd dut(.clk(clk),.rst(rst),.frame(frame),.nom(24'sd2560),.err(err),.done(done));
integer i, n=0, sum=0;
initial begin repeat(3) @(posedge clk); rst=0;
 for (i=0;i<20;i=i+1) begin repeat(2559) @(posedge clk); frame<=1; @(posedge clk); frame<=0; end
 #100 $display("period=2560 clk, nom=2560: %0d reports, sum(err)=%0d, last err=%0d (expect 0)", n, sum, err); $finish; end
always @(posedge clk) if (done) begin n=n+1; sum=sum+err; end
endmodule
