`timescale 1ns/1ps
module tb_top;
reg clk=0; always #10 clk=~clk;
wire [7:0] j3;
dt_dbg #(.N_CAP(`NCAP)) dut(.clk(clk), .j3_out(j3));
// regression speed-up (sample values are unaffected by the throttle)
defparam dut.chain.MS = 2;
defparam dut.COOL = 24'd50000;   // 2 ms cooldown (timing only, values unaffected)
integer tog[0:7]; integer q; reg [7:0] jp; integer maxc=0; initial begin for(q=0;q<8;q=q+1) tog[q]=0; jp=8'hxx; end
always @(j3) begin for(q=0;q<8;q=q+1) if (j3[q]!==jp[q] && $time>2000) tog[q]=tog[q]+1; jp=j3; end
reg [1:0] stp=2'bxx;
always @(posedge dut.clk25) if (dut.st!==stp) begin $display("[%0.3f ms] st %0d -> %0d  fed=%b kidx_l=%0d kidx_r=%0d", $realtime/1e6, stp, dut.st, dut.fed, dut.kidx_l, dut.kidx_r); stp=dut.st; end
// UART 1 Mbaud
localparam real TB=1000.0; integer i; reg [7:0] b; reg [8*1100-1:0] line=0; integer nerr=0;
initial begin #3000; forever begin @(negedge j3[1]); #(TB/2); if (j3[1]!==0) nerr=nerr+1; else begin
  for(i=0;i<8;i=i+1) begin #(TB); b[i]=j3[1]; end #(TB); if (j3[1]!==1) nerr=nerr+1;
  if (b==8'h0A) begin $display("[%0.3f ms] DUMP: %0s", $realtime/1e6, line); line=0; end else line={line,b}; end end end
initial begin #(`SIMT); $display("toggles J3[0..7] = %0d %0d %0d %0d %0d %0d %0d %0d ; uart_err=%0d ; cool[19] ever 1? see max cool=%0d", tog[0],tog[1],tog[2],tog[3],tog[4],tog[5],tog[6],tog[7], nerr, maxc); $finish; end
always @(posedge dut.clk25) if (dut.cool>maxc) maxc=dut.cool;
endmodule
