module tbl; reg clk=0; always #5 clk=~clk; reg rst=1,start=0; wire done; wire signed [25:0] y; integer t0;
asrc_lag u(.clk(clk),.rst(rst),.start(start),.d0(26'sd1),.d1(26'sd2),.d2(26'sd3),.d3(26'sd4),.d4(26'sd5),.d5(26'sd6),.mu(24'd8388608),.y(y),.done(done));
initial begin #22 rst=0; @(negedge clk) start=1; t0=$time; @(negedge clk) start=0; @(posedge done); $display("latency start->done = %0d clk", ($time-t0)/10); $finish; end endmodule
