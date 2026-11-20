`timescale 1ns/1ps
// asrc_fd rev B test (verifier): for each of 5 histories (3 ramps, random full scale, sine)
// write L = H[i], R = H[(i+2)%5] (256 each), then request outputs for 3 kernels x n0 x mu
// and compare bit-exactly with gen_fd_vectors.py (ROM + RTL formula). Ramps also checked
// against the ideal y = S*(n0 + k0 + mu) +- 3000 LSB.
module tb_asrc_fd_b;
  reg clk=0; always #4.429 clk=~clk;
  reg rst=1, wr_en=0, wr_ch=0, start=0, ch=0; reg signed [25:0] wr_data=0;
  reg [1:0] ksel=0; reg [8:0] n0=0; reg [7:0] mu_q=0;
  wire signed [25:0] y; wire yv, busy;
  asrc_fd dut(.clk(clk), .rst(rst), .wr_en(wr_en), .wr_ch(wr_ch), .wr_data(wr_data),
    .start(start), .ch(ch), .ksel(ksel), .n0(n0), .mu_q(mu_q), .out_data(y), .out_valid(yv), .busy(busy));
  integer Hf [0:1279]; integer tv;
  integer fh, fv, r, i, m, hi0, c, hi, ks, nn, mu, ey, ei, err=0, lerr=0, nv=0, cur=-1, maxd=0, d;
  initial begin
    fh=$fopen("fd_hist.txt","r");
    for (i=0;i<1280;i=i+1) begin r=$fscanf(fh,"%d",tv); Hf[i]=tv; end
    fv=$fopen("fd_vec.txt","r");
    repeat(5) @(posedge clk); @(negedge clk); rst=0;
    while (!$feof(fv)) begin
      r=$fscanf(fv,"%d %d %d %d %d %d %d %d\n",hi0,c,hi,ks,nn,mu,ey,ei);
      if (r==8) begin
        if (hi0 != cur) begin                       // load L = H[hi0], R = H[(hi0+2)%5]
          cur=hi0;
          for (m=0;m<256;m=m+1) begin
            @(negedge clk); wr_en=1; wr_ch=0; wr_data=Hf[hi0*256+m];
            @(negedge clk); wr_en=1; wr_ch=1; wr_data=Hf[((hi0+2)%5)*256+m];
          end
          @(negedge clk); wr_en=0;
        end
        @(negedge clk); ksel=ks; n0=nn; mu_q=mu; ch=c; start=1;
        @(negedge clk); start=0;
        i=0; while (!yv && i<5000) begin @(negedge clk); i=i+1; end
        if (y !== ey[25:0]) begin err=err+1; if (err<=6) $display("MISMATCH hist=%0d ch=%0d ks=%0d n0=%0d mu=%0d: got %0d exp %0d", hi, c, ks, nn, mu, y, ey); end
        if (hi < 3) begin d = y - ei; if (d<0) d=-d; if (d>maxd) maxd=d; if (d > 3000) lerr=lerr+1; end
        nv=nv+1;
      end
    end
    $display("asrc_fd: %0d outputs, bit-exact errors=%0d, ramp |y-ideal| max=%0d LSB (limit 3000), ramp fails=%0d", nv, err, maxd, lerr);
    $display("RESULT: %s", (err==0 && lerr==0 && nv>0) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
