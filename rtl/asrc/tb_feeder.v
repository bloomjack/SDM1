`timescale 1ps/1ps
// asrc_feeder rev B integration test (verifier): real asynchronous I2S in -> rx -> servo ->
// core -> stream_ok supervision. Short servo params (LOCK_N 400, GEAR_N 1500, ACQ 2^6).
// Phases: lock -> stream_ok must open (after geared + UP_TICKS) -> dump 1024 output pairs
// -> stop the I2S clock -> stream_ok must close within 10 ticks.
// -DFS=96000.0 : out of range, stream_ok must never open (fs_ok = 0).
`ifndef OUTF
`define OUTF "feeder_out.txt"
`endif
`ifndef FS
`define FS 48000.0
`endif
module tb_feeder;
  localparam integer HCLK = 4429;
  localparam real TBCK = 1.0e12/(`FS*64.0);
  reg clk=0; always #(HCLK) clk=~clk;
  reg rst=1;
  reg bck=0, lrck=1, din=0, run_i2s=1;
  integer tc=0; reg tick=0;
  always @(posedge clk) begin tc <= rst ? 0 : tc + 1; tick <= !rst && (tc % 2560 == 2559); end
  wire signed [25:0] ol, orr; wire ov, sok; wire [15:0] st;
  asrc_feeder #(.LOCK_N(400), .GEAR_N(1500), .ACQ_LOG2(6), .UP_TICKS(50)) dut(
    .clk(clk), .rst(rst), .tick(tick), .bck_i(bck), .lrck_i(lrck), .din_i(din),
    .out_l(ol), .out_r(orr), .out_valid(ov), .stream_ok(sok),
    .dbg_locked(), .dbg_timeout(), .dbg_frame(), .dbg_status(st));
  // I2S master: sine L 997 Hz, R 7 kHz, 0.5 FS, 24 bit, 32 BCK/slot, jitter +-2 ns
  integer seed=3, n=0, k, ch; reg [23:0] w;
  // edges on an ABSOLUTE schedule: ideal time + bounded jitter (+-2 ns), no random walk
  real t0, tb_; integer hb;
  task at(input real t); begin if (t > $realtime) #(t - $realtime); end endtask
  initial begin
    repeat(5) @(posedge clk); rst=0; #(777777); t0=$realtime; hb=0;
    while (run_i2s) begin
      for (ch=0; ch<2; ch=ch+1) begin
        w = $rtoi(0.5*8388607.0*$sin(6.283185307179586*(ch ? 7000.0 : 997.0)*n/`FS));
        for (k=0;k<32;k=k+1) begin
          at(t0 + hb*TBCK/2.0 + ($random(seed)%2000)); bck=0; hb=hb+1;
          #(20000); lrck=ch; din=(k>=1 && k<=24) ? w[24-k] : 1'b0;
          at(t0 + hb*TBCK/2.0 + ($random(seed)%2000)); bck=1; hb=hb+1;
        end
      end
      n=n+1;
    end
  end
  integer ti=0, open_t=-1, close_t=-1, stop_t=-1, nd=0, fd;
  initial fd=$fopen(`OUTF,"w");
  always @(posedge clk) if (tick) begin
    ti=ti+1;
    if (ti % 200 == 0 || (ti > 62 && ti < 70)) $display("[tick %0d] st=%b e=%0d/2^16 R=%0d/2^16 lockcnt=%0d nrun=%0d slack=%0d", ti, st[15:4], dut.e_s >>> 24, dut.R_s >>> 24, dut.servo.lockcnt, dut.servo.nrun, dut.slack_l);
    if (sok && open_t<0) begin open_t=ti; $display("[tick %0d] stream_ok opened, status=%b", ti, st); end
    if (open_t>0 && stop_t<0 && nd>=1024) begin run_i2s=0; stop_t=ti; $display("[tick %0d] I2S stopped", ti); end
    if (stop_t>0 && !sok && close_t<0) begin close_t=ti; $display("[tick %0d] stream_ok closed (%0d ticks after stop), status=%b", ti, ti-stop_t, st); end
    if ((close_t>0 && ti>close_t+5) || ti>=3200) begin
`ifdef OOR
      $display("OOR fs=%0.0f: stream_ok opened=%0d status=%b (fs_ok bit 9)", `FS, open_t, st);
      $display("RESULT: %s", (open_t<0 && st[9]==1'b0) ? "PASS" : "FAIL");
`else
      $display("feeder fs=%0.0f: open@%0d dumped=%0d close after %0d ticks", `FS, open_t, nd, close_t-stop_t);
      $display("RESULT: %s", (open_t>0 && nd>=1024 && close_t>0 && close_t-stop_t<=10) ? "PASS" : "FAIL");
`endif
      $fclose(fd); $finish;
    end
  end
  always @(posedge clk) if (ov && sok && stop_t<0) begin #1; $fdisplay(fd, "%0d %0d %0d", ti, ol, orr); nd=nd+1; end
endmodule
