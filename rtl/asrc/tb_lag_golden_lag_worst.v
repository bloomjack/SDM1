`timescale 1ns/1ps
// Lagrange (Farrow) self-check against golden_lag_worst/lag_*.txt from asrc_model.py
module tb_asrc_lag;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 1, start = 0;
  reg signed [25:0] d0=0,d1=0,d2=0,d3=0,d4=0,d5=0;
  reg [23:0] mu = 0;
  wire signed [25:0] y; wire done;
  asrc_lag dut(.clk(clk), .rst(rst), .start(start), .d0(d0), .d1(d1), .d2(d2), .d3(d3),
    .d4(d4), .d5(d5), .mu(mu), .y(y), .done(done));
  integer fi, fo, i, n = 0, err = 0;
  integer a,b,c,dd,e,f,mv, exp_y;
  initial begin
    fi = $fopen("golden_lag_worst/lag_in.txt", "r");
    fo = $fopen("golden_lag_worst/lag_out.txt", "r");
    repeat (3) @(posedge clk); @(negedge clk); rst = 0;
    for (i = 0; i < 300; i = i + 1) begin
      if ($fscanf(fi, "%d %d %d %d %d %d %d\n", a,b,c,dd,e,f,mv) != 7) begin
        $display("ERROR: lag_in EOF"); $finish; end
      d0 = a; d1 = b; d2 = c; d3 = dd; d4 = e; d5 = f; mu = mv;
      start = 1; @(negedge clk); start = 0;
      @(posedge done); @(negedge clk);
      if ($fscanf(fo, "%d\n", exp_y) != 1) begin $display("ERROR: lag_out EOF"); $finish; end
      if (y !== exp_y[25:0]) begin
        err = err + 1;
        if (err <= 10) $display("MISMATCH #%0d got %0d exp %0d", n, y, exp_y);
      end
      n = n + 1;
    end
    $display("asrc_lag: outputs=%0d errors=%0d", n, err);
    $display("RESULT: %s", (err == 0) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
