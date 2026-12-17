`timescale 1ns/1ps
// RTL control experiment for the bench "silent after a while" symptom.
// No ASRC: feed a constant DC 0.25 FS pair at exactly the fs rate and let the
// real pcm_sdm_chain + fade_muten + fault_agg + mbd_out run. If the RTL is clean,
// kill must never assert, gain must reach 105513 and the MBD code must settle
// at the DC value; a spurious critical event would show up here as a kill.
module tb;
  reg clk = 0; always #4.429 clk = ~clk;
  reg rst = 1;

  // fs tick exactly as dac_top: registered pulse every 2560 clocks
  reg [11:0] tc = 0;
  reg        fs_tick = 0;
  always @(posedge clk) begin
    fs_tick <= (tc == 12'd0);
    tc      <= (tc == 12'd2559) ? 12'd0 : tc + 12'd1;
  end

  // feeder handshake model (same as dac_top): pend L, then R
  reg pend_l = 0, pend_r = 0;
  wire pcm_ready;
  wire feed_ch    = ~pend_l;
  wire feed_valid = (pend_l | pend_r) & pcm_ready;
  localparam signed [23:0] DC = 24'sd2097152;   // 0.25 FS
  wire signed [23:0] feed_pcm = DC;

  wire signed [17:0] gain;
  wire               muten, kill;
  wire [2:0]         fstate;
  wire [1:0]         level;

  wire signed [7:0] k_out;
  wire              k_valid, k_ch;
  wire              dt_ovf, sdm_sat, mbd_ovf;
  wire signed [28:0] xq;
  wire signed [6:0]  mbd_w, mbd_b;
  wire               bck, bck_b, lrck, mbd_ready;

  fade_muten fade (
    .clk(clk), .rst(rst), .tick(fs_tick),
    .stream_ok(1'b1), .spi_done(1'b1), .kill(kill),
    .gain(gain), .unmute(muten), .state(fstate)
  );

  fault_agg #(.KILL_HOLD(4410)) fagg (
    .clk(clk), .rst(rst), .tick(fs_tick), .run(1'b1),
    .core_udf(1'b0), .core_ovf(1'b0), .core_late(1'b0), .rx_ovf(1'b0), .slot_err(1'b0),
    .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat),
    .kill(kill), .level(level), .src()
  );

  pcm_sdm_chain #(.MS_DIV(10)) chain (
    .clk(clk), .rst(rst),
    .pcm_valid(feed_valid), .pcm_ch(feed_ch), .pcm(feed_pcm), .gain(gain),
    .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
    .dbg_iv(), .dbg_ich(), .dbg_xint(xq), .dbg_v0(), .dbg_v1(),
    .dbg_idata(), .dbg_empty(), .dbg_afull(),
    .ovf(dt_ovf), .sdm_sat(sdm_sat)
  );

  mbd_out #(.HALF(10), .LRCK_BCK(128), .PHASE(0)) mbd (
    .clk(clk), .rst(rst),
    .k_valid(k_valid), .k_ch(k_ch), .k_code(k_out),
    .k_ready(mbd_ready), .bck(bck), .bck_b(bck_b), .lrck(lrck),
    .mbd(mbd_w), .mbd_b(mbd_b), .ovf(mbd_ovf)
  );

  // feeder model
  always @(posedge clk) begin
    if (rst) begin pend_l <= 0; pend_r <= 0; end
    else begin
      pend_l <= fs_tick | (pend_l & ~(feed_valid & ~feed_ch));
      pend_r <= fs_tick | (pend_r & ~(feed_valid &  feed_ch));
    end
  end

  // statistics
  integer nt = 0, nk = 0, nchg = 0, nkill = 0, nclamp = 0;
  reg signed [6:0] mbd_q = 0;
  reg [17:0] gmax = 0;
  reg        saw_idle = 0, saw_gnom = 0, saw_xq = 0;
  always @(posedge clk) begin
    if (mbd_w !== mbd_q) begin nchg <= nchg + 1; mbd_q <= mbd_w; end
    if (k_valid) nk <= nk + 1;
    if (kill) nkill <= nkill + 1;
    if (sdm_sat) nclamp <= nclamp + 1;
    if (gain > gmax) gmax <= gain;
    if (fstate == 3'd3) saw_idle <= 1'b1;
    if (gain == 18'd105513) saw_gnom <= 1'b1;
    if (|xq[25:18]) saw_xq <= 1'b1;
    if (fs_tick) begin
      nt <= nt + 1;
      if ((nt % 100) == 0)
        $display("t=%0d tick=%0d gain=%0d st=%0d muten=%0d kill=%0d dt_ovf=%0d mbd_ovf=%0d sat=%0d xq=%0d mbd=%0d k=%0d",
                 $time, nt, gain, fstate, muten, kill, dt_ovf, mbd_ovf, sdm_sat, xq, mbd_w, nk);
    end
  end

  initial begin
    repeat (10) @(posedge clk);
    rst = 0;
    while (nt < 1200) @(posedge clk);   // 1200 fs ticks ~ 27 ms
    $display("SUMMARY ticks=%0d k=%0d mbd_changes=%0d kills=%0d clamps=%0d gmax=%0d idle=%0d gnom=%0d xq=%0d",
             nt, nk, nchg, nkill, nclamp, gmax, saw_idle, saw_gnom, saw_xq);
    if (nkill == 0 && nclamp == 0 && saw_idle && saw_gnom && saw_xq && nt > 1000)
      $display("RESULT: PASS");
    else
      $display("RESULT: FAIL");
    $finish;
  end
endmodule
