`timescale 1ns/1ps
module tb_hb6;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  wire [2:0] ca; wire signed [17:0] cd;

  hb_stage #(.L(12), .AW(3)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(1'b0),
    .in_data(in_data), .in_ready(in_ready), .out_valid(out_valid), .out_ch(), .out_data(out_data),
    .out_ready(1'b1), .caddr(ca), .coef(cd));
  coef_rom_6 rom(.addr(ca), .data(cd));

  integer f, i, n=0;
  initial f = $fopen("hb6_got.txt", "w");
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<20;i=i+1) begin
      while (!in_ready) @(negedge clk);
      in_data = 26'sd1000000 + i*26'sd37;
      in_valid = 1;
      @(negedge clk);
      in_valid = 0;
    end
    repeat(400) @(negedge clk);
    $fclose(f);
    $display("done outputs=%0d", n);
    $finish;
  end
  always @(posedge clk) if (!rst && (dut.st==5 || dut.st==6)) $display("FIN/SAT st=%0d acc=%0d p_r=%0d acc_f=%0d ev=%0d j=%0d", dut.st, dut.acc, dut.p_r, dut.acc_f, dut.ev_sat, dut.j);
  always @(posedge clk) if (!rst && (dut.st==2 || dut.st==4)) $display("st=%0d j=%0d wpw=%0d addrA=%0d addrB=%0d doa=%0d dob=%0d s_r=%0d c_r=%0d", dut.st, dut.j, dut.wpw, dut.addrA, dut.addrB, dut.doa, dut.dob, dut.s_r, dut.c_r);
  always @(negedge clk) if (!rst && out_valid) begin
    $fwrite(f, "%0d\n", out_data);
    n = n + 1;
  end
endmodule
