// TB for test_gen NCO — dumps j3_out (top byte) and phase top bits per clock.
// Compare in Python bit-exact vs sine_rom_body reference + accumulator model.

`timescale 1ns/1ps

module tb_test_gen;
reg clk = 0;
always #10 clk = ~clk;   // 50 MHz

wire [7:0] j3_out;
wire [9:0] dbg_addr;

test_gen dut (
    .clk(clk),
    .j3_out(j3_out)
);

assign dbg_addr = dut.phase[31:22];

integer f;
integer i;
initial begin
    f = $fopen("tb_out.txt", "w");
    // wait 3 clocks, then dump 2 full periods (1024 clocks)
    for (i = 0; i < 3; i = i + 1) @(posedge clk);
    for (i = 0; i < 1024; i = i + 1) begin
        @(posedge clk);
        $fwrite(f, "%0d %0d\n", dbg_addr, j3_out);
    end
    $fclose(f);
    $finish;
end
endmodule
