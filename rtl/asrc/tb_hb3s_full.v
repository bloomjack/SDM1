`timescale 1ns/1ps
module tb_hb3s_full;
  localparam integer L  = (`ST==1) ? 100 : (`ST==2) ? 18 : 14;
  localparam integer AW = (`ST==1) ? 6   : (`ST==2) ? 4  : 3;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0, in_ch=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid, out_ch; wire signed [25:0] out_data;
  wire [AW-1:0] ca; wire signed [26:0] cd;
  reg out_ready=1;
`ifdef BP
  always @(posedge clk) out_ready <= ($random & 3) != 0;
`endif
  asrc_hb3s #(.L(L), .AW(AW)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ch(in_ch), .in_ready(in_ready), .out_valid(out_valid), .out_ch(out_ch),
    .out_data(out_data), .out_ready(out_ready), .caddr(ca), .coef(cd));
  generate if (`ST==1) begin : g1 asrc_coef_1 rom(.addr(ca), .data(cd)); end
  else if (`ST==2) begin : g2 asrc_coef_2 rom(.addr(ca), .data(cd)); end
  else begin : g3 asrc_coef_3 rom(.addr(ca), .data(cd)); end endgenerate
  integer fl, fr, gl, gr, r1, r2, xl, xr, ex, n=0, nl=0, nr=0, err=0, nin=0;
  initial begin
    fl=$fopen(`FL,"r"); fr=$fopen(`FR,"r"); gl=$fopen(`GL,"r"); gr=$fopen(`GR,"r");
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    while (!$feof(fl)) begin
      r1=$fscanf(fl,"%d\n",xl); r2=$fscanf(fr,"%d\n",xr);
      while(!in_ready) @(negedge clk); in_data=xl[25:0]; in_ch=0; in_valid=1; @(negedge clk); in_valid=0;
      while(!in_ready) @(negedge clk); in_data=xr[25:0]; in_ch=1; in_valid=1; @(negedge clk); in_valid=0;
      nin=nin+1;
    end
    while (nl < 2*nin || nr < 2*nin) @(negedge clk);
    $display("hb3s ST%0d: in=%0d pairs, out L=%0d R=%0d, errors=%0d", `ST, nin, nl, nr, err);
    $display("RESULT: %s", (err==0) ? "PASS" : "FAIL"); $finish;
  end
  always @(negedge clk) if (!rst && out_valid && out_ready) begin
    if (out_ch) begin r1=$fscanf(gr,"%d\n",ex); nr=nr+1; end else begin r1=$fscanf(gl,"%d\n",ex); nl=nl+1; end
    if (out_data !== ex[25:0]) begin err=err+1; if (err<=4) $display("MISMATCH ch=%b got %0d exp %0d", out_ch, out_data, ex); end
  end
endmodule
