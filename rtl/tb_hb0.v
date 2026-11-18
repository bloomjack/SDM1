`timescale 1ns/1ps
module tb_hb0;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  wire [5:0] ca; wire signed [17:0] cd;
  hb_stage #(.L(100), .AW(6)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(1'b0),
    .in_data(in_data), .in_ready(in_ready), .out_valid(out_valid), .out_ch(), .out_data(out_data),
    .out_ready(1'b1), .caddr(ca), .coef(cd));
  coef_rom_0 rom(.addr(ca), .data(cd));
  integer f, i, n=0;
  initial f = $fopen("hb0_got.txt", "w");
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<40;i=i+1) begin
      while (!in_ready) @(negedge clk);
      in_data = 26'sd1000000 + i*26'sd37;
      in_valid = 1; @(negedge clk); in_valid = 0;
    end
    repeat(2000) @(negedge clk);
    $fclose(f); $display("done outputs=%0d", n); $finish;
  end
  always @(negedge clk) if (!rst && out_valid) begin
    $fwrite(f, "%0d\n", out_data); n = n + 1;
  end
endmodule
