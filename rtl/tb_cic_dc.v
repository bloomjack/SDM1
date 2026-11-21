`timescale 1ns/1ps
// T21: cic128 scale invariance: constant code k -> pcm = k << OS for R = 32 and 128 (N=4, OS=16),
// plus impulse: sum of the decimated impulse response = R^N / 2^(GROW-OS) * ... = 2^OS (k=1 over R outputs).
module tb;
  reg clk=0, rst=1; always #4.43 clk=~clk;
  reg signed [6:0] k=0; reg stb=0;
  wire signed [23:0] p32, p128; wire s32, s128;
  cic128 #(.N(4),.R(32),.OS(16))  c32 (.clk(clk),.rst(rst),.k(k),.k_stb(stb),.pcm(p32),.pcm_stb(s32));
  cic128 #(.N(4),.R(128),.OS(16)) c128(.clk(clk),.rst(rst),.k(k),.k_stb(stb),.pcm(p128),.pcm_stb(s128));
  integer i, n32=0, n128=0, bad=0, ph; integer sum32=0, sum128=0;
  always @(posedge clk) begin
    if (s32)  begin n32=n32+1;  if (ph==0 && n32>8  && p32  !== 24'sd1310720) bad=bad+1; if (ph==1) sum32=sum32+p32; end
    if (s128) begin n128=n128+1; if (ph==0 && n128>8 && p128 !== 24'sd1310720) bad=bad+1; if (ph==1) sum128=sum128+p128; end
  end
  initial begin
    ph=0; repeat(5) @(posedge clk); rst=0;
    for (i=0;i<128*16;i=i+1) begin @(posedge clk); k<=20; stb<=1; @(posedge clk); stb<=0; repeat(18) @(posedge clk); end
    // impulse: reset, one code of 63, then zeros
    rst=1; repeat(3) @(posedge clk); rst=0; ph=1; n32=0; n128=0;
    for (i=0;i<128*8;i=i+1) begin @(posedge clk); k<=(i==3)?63:0; stb<=1; @(posedge clk); stb<=0; repeat(18) @(posedge clk); end
    $display("DC wrong %0d | impulse sum R32 %0d R128 %0d (expect 129024 / 32256 +-4: rounding per output)", bad, sum32, sum128);
    if (bad==0 && (sum32-129024<=4) && (129024-sum32<=4) && (sum128-32256<=4) && (32256-sum128<=4)) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end
endmodule
