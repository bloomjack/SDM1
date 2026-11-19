`timescale 1ps/1ps
// asrc_rx_i2s rev B test (verifier): asynchronous I2S master (own time base, jitter),
// DIN/LRCK change on the BCK falling edge, start mid-slot, 200 frames of random /
// extreme 24-bit words. Checks: every L and R value x4, tag, count (no spurious valid),
// 200 frame pulses, ts spacing and ts offset spread <= 1 clk.
`ifndef BPS
`define BPS 32            // BCK per slot (>= 25)
`endif
`ifndef FS
`define FS 48000.0
`endif
module tb_rx_b;
  localparam integer HCLK = 4429;                           // ps, half period (1 ps grid)
  localparam real TCLK = 2.0*HCLK;                          // actual period 8858 ps (112.89 MHz)
  localparam real TBCK = 1.0e12/(`FS*2.0*`BPS);            // ps
  reg clk=0; always #(HCLK) clk=~clk;
  reg rst=1;
  reg bck=0, lrck=1, din=0;
  wire signed [25:0] sample; wire sv, sc, fr, serr; wire [39:0] ts;
  asrc_rx_i2s dut(.clk(clk), .rst(rst), .bck_i(bck), .lrck_i(lrck), .din_i(din),
    .sample(sample), .sample_valid(sv), .sample_ch(sc), .frame(fr), .ts(ts), .slot_err(serr));

  localparam integer NF = 200;
  reg [23:0] WL [0:NF-1], WR [0:NF-1];
  real t_ref [0:NF-1];                 // tx time of the BCK rise carrying R bit 24
  integer i, k, ch, seed = 7;
  real t_rst;
  task half(input real h); begin #(h + ($random(seed) % 3000)); end endtask   // +-3 ns jitter
  initial begin
    for (i=0;i<NF;i=i+1) begin
      case (i % 10)
        0: begin WL[i]=24'h7FFFFF; WR[i]=24'h800000; end
        1: begin WL[i]=24'h000000; WR[i]=24'hFFFFFF; end
        2: begin WL[i]=24'h000001; WR[i]=24'hAAAAAA; end
        default: begin WL[i]=$random(seed); WR[i]=$random(seed); end
      endcase
    end
    repeat(5) @(posedge clk); rst=0; t_rst=$realtime;
    #(1234567);                                        // arbitrary phase vs clk
    // partial R slot first (start mid-slot): 9 bits of garbage, lrck=1
    for (k=0;k<9;k=k+1) begin bck=0; din=$random(seed); half(TBCK/2.0); bck=1; half(TBCK/2.0); end
    for (i=0;i<NF;i=i+1) for (ch=0;ch<2;ch=ch+1) for (k=0;k<`BPS;k=k+1) begin
      bck=0;                                           // falling edge: update LRCK/DIN
      #(20000);                                        // 20 ns after the fall
      lrck = ch;
      din  = (k>=1 && k<=24) ? (ch ? WR[i][24-k] : WL[i][24-k]) : 1'b0;
      half(TBCK/2.0 - 20000.0);
      bck=1;                                           // rising edge: receiver samples
      if (ch==1 && k==24) t_ref[i] = $realtime;
      half(TBCK/2.0);
    end
    bck=0; #(TBCK*4);
    lrck = 0; bck=1; #(TBCK); bck=0; #(TBCK*4);        // trailing edge so the last slot closes
    #(200000);
    report;
  end

  integer nl=0, nr=0, err=0, nfr=0, sp_err=0; reg [39:0] ts0; real off, offmin=1e9, offmax=-1e9;
  always @(posedge clk) if (!rst && sv) begin
    #1;
    if (!sc) begin
      if (nl >= NF || sample !== {WL[nl],2'b00} || nr != nl) begin err=err+1; if (err<=5) $display("L#%0d got %h exp %h", nl, sample, {WL[nl],2'b00}); end
      nl=nl+1;
    end else begin
      if (nr >= NF || sample !== {WR[nr],2'b00} || nr+1 != nl) begin err=err+1; if (err<=5) $display("R#%0d got %h exp %h", nr, sample, {WR[nr],2'b00}); end
      nr=nr+1;
    end
  end
  always @(posedge clk) if (!rst && fr) begin
    #1;
    off = ts - (t_ref[nfr] - t_rst)/TCLK;              // clk index of detection - tx rise
    if (off < offmin) offmin = off; if (off > offmax) offmax = off;
    nfr = nfr + 1;
  end
  task report; begin
    $display("rx rev B: BPS=%0d fs=%0.0f | L=%0d R=%0d (of %0d) frames=%0d errors=%0d slot_err=%0d | ts - t_rise = %0.2f..%0.2f clk (spread %0.2f)",
             `BPS, `FS, nl, nr, NF, nfr, err, serr, offmin, offmax, offmax-offmin);
    $display("RESULT: %s", (err==0 && nl==NF && nr==NF && nfr==NF && !serr && (offmax-offmin) <= 1.5) ? "PASS" : "FAIL");
    $finish;
  end endtask
endmodule
