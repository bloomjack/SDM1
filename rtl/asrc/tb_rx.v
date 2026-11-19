`timescale 1ns/1ps
module tb_rx;
  reg clk=0; always #5 clk=~clk;
  reg rst=1;
  // I2S master at f_in = clk/2352 (48 kHz), BCK = 32*f_in, LRCK half = 32 BCK
  reg bck=0, lrck=0, din=0;
  reg [15:0] div=0; reg [5:0] bc=0;
  integer l=0, r=0;   // sample indices
  reg [31:0] slot; integer bi;
  task send_slot(input [23:0] s); integer k; begin
    for (k=0;k<32;k=k+1) begin
      @(negedge clk); bck=1;
      din = (k==0) ? 1'b0 : (k<=24 ? s[24-k] : 1'b0);
      @(negedge clk); bck=0;
    end
  end endtask
  wire signed [25:0] sample; wire sv, sc, fr; wire [39:0] ts;
  asrc_rx_i2s dut(.clk(clk), .rst(rst), .bck_i(bck), .lrck_i(lrck), .din_i(din),
    .sample(sample), .sample_valid(sv), .sample_ch(sc), .frame(fr), .ts(ts));
  integer n=0, err=0, nf=0;
  always @(posedge clk) if (!rst && fr) nf = nf + 1;
  always @(negedge clk) if (!rst && dut.sample_valid) begin
    n = n + 1;
    if (n<=3) $display("dbg n=%0d sh=%h bitc=%0d", n, dut.sh, dut.bitc);
    if (sc) begin if ($signed(sample) !== ((-r*1000) << 2)) begin err=err+1; if(err<=5) $display("R bad %0d got %0d exp %0d", r, sample, (-r*1000)<<2); end r=r+1; end
    else    begin if ($signed(sample) !== (( l*1000) << 2)) begin err=err+1; if(err<=5) $display("L bad %0d got %0d exp %0d", l, sample, (l*1000)<<2); end l=l+1; end
  end
  integer i;
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<200;i=i+1) begin
      lrck = 0; send_slot(l*1000);
      lrck = 1; send_slot((-i*1000) & 24'hFFFFFF);
    end
    repeat(100) @(negedge clk);
    $display("rx: samples=%0d (L=%0d R=%0d) frames=%0d errors=%0d", n, l, r, nf, err);
    $display("RESULT: %s", (err==0 && l==199 && r==200 && nf==199) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
