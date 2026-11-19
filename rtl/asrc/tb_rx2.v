`timescale 1ns/1ps
module tb_rx2;
  reg clk=0; always #5 clk=~clk;
  reg rst=1;
  reg bck=0, lrck=0, din=0;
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
  integer f, i;
  initial begin
    f=$fopen("rx_trace.txt","w");
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    lrck=0; send_slot(24'd500);
    lrck=1; send_slot(24'hFFFFF);
    lrck=0; send_slot(24'd1000);
    lrck=1; send_slot(24'hFFFC18);
    lrck=0; send_slot(24'd1500);
    repeat(20) @(negedge clk);
    $fclose(f); $display("trace done"); $finish;
  end
  always @(posedge clk) if (!rst)
    $fwrite(f, "%0t bck=%b lr=%b din=%b rise=%b lre=%b bitc=%0d sh=%h samp=%0d sv=%b ch=%b\n",
      $time, bck, lrck, din, dut.bck_rise, dut.lrck_e, dut.bitc, dut.sh, sample, sv, sc);
endmodule
