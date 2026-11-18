`timescale 1ns/1ps
// i2s_tx vs reference receivers. Sends x[n] = round(A*sin(2*pi*n/16)) once per frame (fs = 25e6/(64*DIV)).
//  RX_I2S : Philips I2S (= PCM5102A with FMT=Low, = sigrok i2s decoder): bit sampled on the rising BCK
//           at which WS is first seen changed is the LSB of the previous word; MSB follows on the next rising edge.
//  RX_LJ  : left-justified (PCM5102A with FMT=High): MSB is the bit sampled at the rising edge where WS is first seen changed.
module tb;
reg clk=0; always #20 clk=~clk;           // 25 MHz
reg rst=1;
localparam integer DIV = `DIV;
localparam integer FR  = 64*DIV;          // clk per frame
reg signed [23:0] x; reg stb=0;
wire bck, lrck, sd;
i2s_tx #(.DIV(DIV)) dut(.clk(clk),.rst(rst),.pcm_l(x),.pcm_r(-x),.pcm_stb(stb),.bck(bck),.lrck(lrck),.sdout(sd));
// stimulus: new sample every frame, L = x, R = -x (to see channel mapping)
integer n=0; reg signed [23:0] tab [0:15];
initial begin tab[0]=24'sd0; tab[1]=24'sd1028653; tab[2]=24'sd1900703; tab[3]=24'sd2483388; tab[4]=24'sd2688000; tab[5]=24'sd2483388; tab[6]=24'sd1900703; tab[7]=24'sd1028653; tab[8]=24'sd0; tab[9]=-24'sd1028653; tab[10]=-24'sd1900703; tab[11]=-24'sd2483388; tab[12]=-24'sd2688000; tab[13]=-24'sd2483388; tab[14]=-24'sd1900703; tab[15]=-24'sd1028653; end
initial begin x=0; repeat(5) @(posedge clk); rst=0;
  forever begin repeat(FR-1) @(negedge clk); x = tab[n%16]; stb=1; @(negedge clk); stb=0; n=n+1; end
end
// --- receivers ---
reg [31:0] wI=0, wL=0; reg owsI=1, owsL=1; integer cI=0, cL=0;
integer nfr=0; reg signed [31:0] lastI_L, lastI_R, lastL_L, lastL_R;
always @(posedge bck) begin
  // Philips
  wI = {wI[30:0], sd};
  if (lrck != owsI) begin if (owsI==0) lastI_L = wI; else lastI_R = wI; wI = 0; end
  owsI = lrck;
  // LJ
  if (lrck != owsL) begin if (owsL==0) lastL_L = wL; else lastL_R = wL; wL = {31'b0, sd}; end
  else wL = {wL[30:0], sd};
  owsL = lrck;
end
// print 16 frames, then self-check: received L must equal the sent table (cyclic), R must equal -table
integer k, sh, i, ok, okL, okR; reg signed [23:0] rl [0:31]; reg signed [23:0] rr [0:31];
initial begin
  #(FR*40*6);
  $display("  frame | sigrok/I2S word L | DAC(FMT=I2S) L | DAC(FMT=LJ) L");
  for (k=0;k<32;k=k+1) begin
    @(negedge lrck); #1;
    rl[k] = $signed(lastI_L)>>>8; rr[k] = $signed(lastI_R)>>>8;
    if (k<16) $display("  %5d | %08h          | %10d     | %10d", k, lastI_L, $signed(lastI_L)>>>8, $signed(lastL_L)>>>8);
  end
  okL=0; okR=0;
  for (sh=0; sh<16; sh=sh+1) begin
    ok=1; for (i=0;i<32;i=i+1) if (rl[i] !== tab[(i+sh)%16]) ok=0; if (ok) okL=1;
    ok=1; for (i=0;i<32;i=i+1) if (rr[i] !== -tab[(i+sh)%16]) ok=0; if (ok) okR=1;
  end
  $display("RESULT DIV=%0d: L %s, R %s (Philips-I2S receiver = PCM5102A FMT=Low = sigrok)", DIV, okL?"PASS":"FAIL", okR?"PASS":"FAIL");
  $finish;
end
endmodule
