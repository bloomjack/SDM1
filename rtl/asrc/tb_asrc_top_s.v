`timescale 1ns/1ps
module tb_asrc_top_s;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0, in_ch=0;
  reg signed [25:0] in_data=0;
  wire in_ready, out_valid, dbg_dense;
  wire signed [25:0] out_l, out_r;
  localparam [45:0] R = 46'd19147957599364;
  asrc_top_s dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
    .in_ready(in_ready), .R(R), .out_l(out_l), .out_r(out_r), .out_valid(out_valid), .dbg_dense(dbg_dense));
  integer fi, ft, r, xi, exp, n=0, err=0;
  integer ng, mg, q0,q1,q2,q3,q4,q5, yg;
  initial begin
    fi=$fopen("golden/resample_x.txt","r"); ft=$fopen("golden/resample_trace_nd.txt","r");
    if (fi==0 || ft==0) begin $display("ERROR: golden missing"); $finish; end
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    while (!$feof(fi)) begin
      r=$fscanf(fi,"%d\n",xi);
      if (r==1) begin
        while(!in_ready) @(negedge clk);
        in_data=xi[25:0]; in_ch=0; in_valid=1; @(negedge clk); in_valid=0;
        while(!in_ready) @(negedge clk);
        in_data=xi[25:0]; in_ch=1; in_valid=1; @(negedge clk); in_valid=0;
      end
    end
    repeat(4000) @(negedge clk);
    $display("asrc_top_s: outputs=%0d L-errors=%0d", n, err);
    $display("RESULT: %s", (err==0 && n==368) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (!rst && out_valid) begin
    r = $fscanf(ft,"%d %d %d %d %d %d %d %d %d\n", ng, mg, q0, q1, q2, q3, q4, q5, yg);
    exp = yg;
    if (out_l !== exp[25:0] || out_r !== exp[25:0]) begin
      err=err+1;
      if (err<=6) $display("MISMATCH #%0d L=%0d R=%0d exp %0d", n, out_l, out_r, exp);
    end
    n=n+1;
  end
endmodule
