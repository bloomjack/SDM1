`timescale 1ns/1ps
// T20: dac_top glue with the REAL feed handshake (pend_l/pend_r, feed_pcm switches to R one
// clock after L is accepted) -> dt_chain -> 2x cic128(R=32) -> pcm_mon. MODE 0: L = R
// (identical tone), MODE 1: R = -L. Checks: stage-0 history per channel (catches H7: L written
// with R), k-stream L == R at equal index (MODE 0), monitor L == R (MODE 0) / L + R ~ 0 (MODE 1),
// no CIC strobe coincidence, no pcm_mon queue error. MODE 2 (verifier H7b): R = -L and the
// gain changes EVERY tick (fade ramp through SCALE=1): stage-0 write must use the gain
// latched at the handshake of that sample.
module tb;
  reg clk=0, rst=1; always #4.43 clk=~clk;
  reg [11:0] tick=0; wire fs_tick=(tick==0);
  reg pend_l=0, pend_r=0; integer n=0;
  wire pcm_ready; wire feed_ch=~pend_l; wire feed_valid=(pend_l|pend_r)&pcm_ready;
  reg signed [23:0] sl=0, sr=0;
  reg [17:0] gain_w = 18'd87556;
  wire signed [23:0] feed_pcm = feed_ch ? sr : sl;
  wire signed [7:0] k_out; wire k_valid,k_ch,ovf,sat;
  dt_chain #(.MS(10)) chain(.clk(clk),.rst(rst),.pcm_valid(feed_valid),.pcm_ch(feed_ch),.pcm(feed_pcm),
    .gain(gain_w),.pcm_ready(pcm_ready),.k_out(k_out),.k_valid(k_valid),.k_ch(k_ch),
    .dbg_iv(),.dbg_ich(),.dbg_xint(),.dbg_v0(),.dbg_v1(),.ovf(ovf),.sdm_sat(sat));
  wire signed [23:0] cl, cr; wire csl, csr;
  cic128 #(.N(4),.R(32),.OS(16)) cicl(.clk(clk),.rst(rst),.k(k_out[6:0]),.k_stb(k_valid&~k_ch),.pcm(cl),.pcm_stb(csl));
  cic128 #(.N(4),.R(32),.OS(16)) cicr(.clk(clk),.rst(rst),.k(k_out[6:0]),.k_stb(k_valid&k_ch),.pcm(cr),.pcm_stb(csr));
  wire signed [23:0] ml, mr; wire mv, merr;
  pcm_mon mon(.clk(clk),.rst(rst),.in_valid(csl|csr),.in_ch(csr),.in_data(csr?cr:cl),.out_valid(mv),.out_l(ml),.out_r(mr),.err(merr));
  // reference: expected stage-0 sample = sat26((x26*gain + 65536) >>> 17)
  function signed [25:0] g26(input signed [23:0] x, input [17:0] g);
    reg signed [44:0] p; begin p = $signed({x,2'b00}) * $signed({1'b0,g}); g26 = (p + 45'sd65536) >>> 17; end
  endfunction
  reg [17:0] lat_gl, lat_gr; integer ndg = 0;
  reg signed [23:0] lat_l, lat_r; integer bad0=0, nw=0, coin=0, nmon=0, badm=0, maxd=0, d;
  // the sample a channel was fed with = feed_pcm at the handshake
  always @(posedge clk) if (feed_valid) begin if (feed_ch) begin lat_r <= feed_pcm; lat_gr <= gain_w; end else begin lat_l <= feed_pcm; lat_gl <= gain_w; end end
  // The gain product is registered at the S_10 edge, so gsatv is the CURRENT sample's
  // product during S_11 (checking at S_10 compared the previous sample's product - the
  // check was stale since the S_9..S_12 gain states were added).
  always @(posedge clk) if (chain.interp.s0.st==4'd11) begin
    nw = nw + 1;
    if (chain.interp.s0.wch_d && lat_gr != lat_gl) ndg = ndg + 1;
    if (chain.interp.s0.gsatv !== g26(chain.interp.s0.wch_d ? lat_r : lat_l, chain.interp.s0.wch_d ? lat_gr : lat_gl)) bad0 = bad0 + 1;
  end
  // k-stream: per-channel sequences
  reg signed [7:0] kl [0:200000]; reg signed [7:0] kr [0:200000]; integer nkl=0, nkr=0, i, kbad=0;
  always @(posedge clk) if (k_valid) begin if (k_ch) begin kr[nkr]=k_out; nkr=nkr+1; end else begin kl[nkl]=k_out; nkl=nkl+1; end end
  always @(posedge clk) begin
    if (csl & csr) coin = coin + 1;
    if (mv) begin
      nmon = nmon + 1;
      d = (`MODE == 0) ? (ml - mr) : (ml + mr); if (d < 0) d = -d;
      if (nmon > 20) begin if (d > maxd) maxd = d; if (d > `TOL) badm = badm + 1; end
    end
  end
  always @(posedge clk) if (!rst && `MODE==2 && tick==12'd50) gain_w <= gain_w ^ 18'd4096;  // between L and R of a tick
  always @(posedge clk) if (!rst) begin
    tick <= (tick==2559)?0:tick+1;
    pend_l <= fs_tick | (pend_l & ~(feed_valid & ~feed_ch));
    pend_r <= fs_tick | (pend_r & ~(feed_valid &  feed_ch));
    if (fs_tick) begin
      sl <= $rtoi(0.5*8388607.0*$sin(6.283185307179586*997.0*n/44100.0));
      if (`MODE==2) gain_w <= (gain_w >= 18'd120000) ? 18'd1000 : gain_w + 18'd997;   // ramp, stays < 2^17 (gain is signed Q1.17)
      sr <= (`MODE==0 ? 1 : -1) * $rtoi(0.5*8388607.0*$sin(6.283185307179586*997.0*n/44100.0));
      n <= n+1;
    end
  end
  initial begin
    repeat(5) @(posedge clk); rst=0;
    repeat(`NCYC) @(posedge clk);
    if (`MODE == 0) for (i = 200; i < ((nkl < nkr) ? nkl : nkr) - 10; i = i + 1) if (kl[i] !== kr[i]) kbad = kbad + 1;
    $display("MODE %0d: stage0 writes %0d (R with gain != L: %0d), wrong %0d | k L/R %0d/%0d, mismatches %0d | mon pairs %0d, bad %0d (max |d| %0d) | cic coincid %0d | merr %0d ovf %0d sat %0d",
      `MODE, nw, ndg, bad0, nkl, nkr, kbad, nmon, badm, maxd, coin, merr, ovf, sat);
    if (bad0==0 && nw>100 && (`MODE!=2 || ndg>100) && kbad==0 && badm==0 && nmon>100 && coin==0 && merr==0 && ovf==0 && sat==0)
      $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end
endmodule
