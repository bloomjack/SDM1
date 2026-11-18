`timescale 1ns/1ps
module tb_asrc_top;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid, dbg_dense;
  wire signed [25:0] out_data; wire signed [23:0] dbg_err;
  reg out_tick=0;
  reg [11:0] tin=0, tout=0;
  reg [31:0] nco=0;
  localparam INC = 32'd18261587;
  always @(posedge clk) begin
    tin  <= (tin == 12'd2351) ? 12'd0 : tin + 12'd1;
    tout <= (tout == 12'd2559) ? 12'd0 : tout + 12'd1;
    in_valid  <= (tin == 12'd0);
    out_tick  <= (tout == 12'd0);
  end
  // input NCO: 997 Hz at f_in = clk/2352
  always @(posedge clk) if (tin == 12'd0) nco <= nco + 32'd1089467;
  always @(posedge clk) in_data <= $rtoi(0.7*8.0e6*$sin(6.283185307*nco/4294967296.0));
  asrc_top dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ready(in_ready),
    .out_tick(out_tick), .inc(INC[39:0]), .out_data(out_data), .out_valid(out_valid),
    .dbg_err(dbg_err), .dbg_dense(dbg_dense));
  integer fo, n=0, nd=0;
  initial begin fo = $fopen("asrc_top_out.txt","w");
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    #6000000; $fclose(fo);
    $display("asrc_top smoke: outputs=%0d dense=%0d last=%0d", n, nd, out_data);
    $finish; end
  always @(posedge clk) begin
    if (dbg_dense) nd = nd + 1;
    if (out_valid) begin $fwrite(fo, "%0d\n", out_data); n = n + 1; end
  end
endmodule
