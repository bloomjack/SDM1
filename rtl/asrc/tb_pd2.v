`timescale 1ns/1ps
module tb_pd2; reg clk=0; always #4.43 clk=~clk; reg rst=1, frame=0;
wire [39:0] ts; wire [23:0] period; wire signed [23:0] err; wire done, timeout;
asrc_pd dut(.clk(clk),.rst(rst),.frame(frame),.nom(24'sd2560),.ts(ts),.period(period),.err(err),.done(done),.timeout(timeout));
integer i, n=0, sum=0, bad=0, pmin=99999, pmax=0;
task fr(input integer p); begin repeat(p-1) @(posedge clk); frame<=1; @(posedge clk); frame<=0; end endtask
initial begin repeat(3) @(posedge clk); rst=0;
 for (i=0;i<20;i=i+1) fr(2560);
 repeat(3) @(posedge clk); $display("A exact 2560: reports=%0d (expect 19) sum(err)=%0d period=%0d timeout=%0d", n, sum, period, timeout);
 n=0; sum=0;
 for (i=0;i<100;i=i+1) fr((i==0)?2556:(i%4==0)?2559:2560);   // i=0: -3 compensates the tb display wait
 repeat(3) @(posedge clk); $display("B mixed 2559/2560 x100: reports=%0d sum(err)=%0d (expect -25)", n, sum);
 repeat(30000) @(posedge clk);
 $display("C 30000 clk without frames: timeout=%0d (expect 1)", timeout);
 n=0; fr(2560); fr(2560); fr(2560);
 repeat(3) @(posedge clk); $display("D return: reports after 3 frames=%0d (expect 2), timeout=%0d", n, timeout);
 $finish; end
always @(posedge clk) if (done) begin n=n+1; sum=sum+err; end
endmodule
