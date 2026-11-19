`timescale 1ns/1ps
// Closed-loop tick-mode test (verifier): asrc_servo + asrc_core_t vs asrc_tick_model golden.
// Frames/samples from golden_tick_441/tick_frames.txt (cycle, L, R), ticks every 2560 clk from T0.
`ifndef NTICK
`define NTICK 5200
`endif
module tb_asrc_tick;
  reg clk=0; always #4.429 clk=~clk;
  reg rst=1;
  reg frame=0, tick=0;
  wire win_go, run, locked, geared, rate_ok, timeout;
  wire [15:0] n_o; wire [23:0] mu_o; wire signed [55:0] e_o, R_o;
  reg in_valid=0, in_ch=0; reg signed [25:0] in_data=0; wire in_ready;
  wire signed [25:0] out_l, out_r; wire out_valid, udf, ovf, late, dbg_dense;
  wire signed [15:0] slack_l; wire [7:0] udf_n, ovf_n;

  asrc_servo #(.LOCK_N(400), .GEAR_N(1500), .ACQ_LOG2(6)) srv(.clk(clk), .rst(rst), .frame(frame), .tick(tick),
    .win_go(win_go), .n_o(n_o), .mu_o(mu_o), .run(run), .locked(locked), .geared(geared),
    .rate_ok(rate_ok), .timeout(timeout), .e_o(e_o), .R_o(R_o));
  asrc_core_t core(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
    .in_ready(in_ready), .tick(tick), .win_go(win_go), .n_i(n_o), .mu_i(mu_o), .err_clr(1'b0), .en(run), .udf_n(udf_n), .ovf_n(ovf_n),
    .out_l(out_l), .out_r(out_r), .out_valid(out_valid), .udf(udf), .ovf(ovf), .late(late),
    .slack_l(slack_l), .dbg_dense(dbg_dense));

  localparam integer NF = 6000, T0 = 500, TICK = 2560;
  reg [39:0] Fc [0:NF-1]; reg signed [25:0] Lx [0:NF-1], Rx [0:NF-1];
  integer nf=0, fi=0, fd, r, a, b, c, go, gi, gl, gr, nout=0, err=0, ti=-1, lock_t=-1, gear_t=-1;
  integer smin=99999, smax=-99999;
  reg signed [25:0] qd [0:15]; reg qc [0:15]; integer qh=0, qt=0;
  reg [8*200:1] line;
  reg in_ready_q = 0; always @(posedge clk) in_ready_q <= in_ready & in_valid;

  initial begin
    fd=$fopen("golden_tick_441/tick_frames.txt","r");
    while (!$feof(fd) && nf < NF) begin r=$fscanf(fd,"%d %d %d\n",a,b,c); if (r==3) begin Fc[nf]=a; Lx[nf]=b; Rx[nf]=c; nf=nf+1; end end
    go=$fopen("golden_tick_441/tick_out.txt","r"); r=$fgets(line, go);
    r=$fscanf(go,"%d %d %d\n",gi,gl,gr);
    repeat(3) @(posedge clk); @(negedge clk); rst=0;
  end

  // events on the servo's own time base (tcnt == clk cycle index after reset)
  wire [39:0] tc = srv.tcnt;
`ifdef GAP0
  always @(posedge clk) if (!rst && fi == `GAP0 && !gapped) begin fi = `GAP0 + `GAPN; gapped = 1; end
`endif
  reg gapped = 0; integer to_seen = 0, rerun_t = -1, lock2_t = -1;
  always @(posedge clk) if (!rst && timeout && gapped) to_seen = 1;
  always @(posedge clk) if (!rst && tick && to_seen && run && rerun_t < 0) rerun_t = ti;
  always @(posedge clk) if (!rst && tick && rerun_t > 0 && locked && lock2_t < 0) lock2_t = ti;
  always @(negedge clk) if (!rst) begin
    frame <= (fi < nf) && (tc == Fc[fi]);
    tick  <= (tc >= T0) && (((tc - T0) % TICK) == 0);
  end
  always @(posedge clk) if (!rst) begin
    if (frame) begin                                  // enqueue L, R of this frame
      qd[qt%16]=Lx[fi]; qc[qt%16]=1'b0; qt=qt+1;
      qd[qt%16]=Rx[fi]; qc[qt%16]=1'b1; qt=qt+1;
      fi=fi+1;
    end
    if (tick) begin
      ti=ti+1;
      if (locked && lock_t<0) lock_t=ti;
      if (geared && gear_t<0) gear_t=ti;
      if (ti == `NTICK) begin
        $display("tick test: ticks=%0d outputs=%0d errors=%0d | udf=%0d ovf=%0d late=%0d | locked@%0d geared@%0d rate_ok=%0d | slack L %0d..%0d",
                 ti, nout, err, udf, ovf, late, lock_t, gear_t, rate_ok, smin, smax);
`ifdef GAP0
        $display("gap test: timeout seen=%0d, re-preset at tick %0d, re-locked at tick %0d | now udf=%0d ovf=%0d late=%0d | events udf_n=%0d ovf_n=%0d",
                 to_seen, rerun_t, lock2_t, udf, ovf, late, udf_n, ovf_n);
        $display("RESULT: %s", (err==0 && to_seen && rerun_t > 0 && lock2_t > 0 && !udf && !ovf && !late && ovf_n == 0) ? "PASS" : "FAIL");
`else
        $display("RESULT: %s", (err==0 && nout>0 && !udf && !ovf && !late) ? "PASS" : "FAIL");
`endif
        $finish;
      end
    end
  end
  // pusher: one word per handshake
  always @(negedge clk) if (!rst) begin
    if (in_valid && in_ready_q) begin in_valid=0; end
    if (!in_valid && qh != qt) begin in_data=qd[qh%16]; in_ch=qc[qh%16]; in_valid=1; qh=qh+1; end
  end
  // compare
  always @(posedge clk) if (!rst && win_go) begin #1; if (slack_l < smin) smin=slack_l; if (slack_l > smax) smax=slack_l; end
  always @(negedge clk) if (!rst && out_valid && !gapped) begin
    if (gi != ti || out_l !== gl[25:0] || out_r !== gr[25:0]) begin
      err=err+1; if (err<=5) $display("MISMATCH tick %0d: got %0d %0d | golden tick %0d: %0d %0d", ti, out_l, out_r, gi, gl, gr);
    end
    nout=nout+1;
    r=$fscanf(go,"%d %d %d\n",gi,gl,gr);
  end
endmodule
