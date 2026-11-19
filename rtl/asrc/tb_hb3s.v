`timescale 1ns/1ps
module tb_hb3s;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0, in_ch=0;
  reg signed [25:0] in_data=0;
  wire in_ready, out_valid, out_ch;
  wire signed [25:0] out_data;
  wire [5:0] ca; wire signed [26:0] cd;
  asrc_hb3s #(.L(18), .AW(4)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ch(in_ch), .in_ready(in_ready), .out_valid(out_valid), .out_ch(out_ch),
    .out_data(out_data), .out_ready(1'b1), .caddr(ca), .coef(cd));
  asrc_coef_2 rom(.addr(ca), .data(cd));
  reg signed [25:0] xl [0:999], xr [0:999];
  integer fl, fr, il=0, ir=0, i, r, n=0, err=0, xi;
  integer fo_l, fo_r, exp;
  initial begin
    fl=$fopen("golden/hb2_in.txt","r"); fo_l=$fopen("golden/hb2s_L_out.txt","r"); fo_r=$fopen("golden/hb2s_R_out.txt","r");
    for (i=0;i<400;i=i+1) begin r=$fscanf(fl,"%d\n",xi); xl[i]=xi; xr[i]=i*1000; end
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<400;i=i+1) begin
      while(!in_ready) @(negedge clk);
      in_data=xl[i]; in_ch=0; in_valid=1; @(negedge clk); in_valid=0;
      while(!in_ready) @(negedge clk);
      in_data=xr[i]; in_ch=1; in_valid=1; @(negedge clk); in_valid=0;
    end
    repeat(1000) @(negedge clk);
    $display("stereo hb3s: outputs=%0d errors=%0d", n, err);
    $display("RESULT: %s", (err==0) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (!rst && out_valid) begin
    r = out_ch ? $fscanf(fo_r,"%d\n",exp) : $fscanf(fo_l,"%d\n",exp);
    if (r!=1 || out_data !== exp[25:0]) begin err=err+1; if (err<=6) $display("MISMATCH #%0d ch=%b got %0d exp %0d", n, out_ch, out_data, exp); end
    n=n+1;
  end
endmodule
