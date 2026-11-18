// test_gen — NCO sine generator (phase 1 bring-up block of the SDM modulator project)
// 32-bit phase accumulator, FREQ word sets output frequency:
//   Fout = clk * FREQ / 2^32. Default FREQ=2^22 -> period 512 clks (97.656 kHz @ 50 MHz clk).
// Sine ROM: sine_rom_lut.v (1024 pts x 18 bits signed, combinational).
// j3_out[7:0] = sample[23:16] (top byte) — observable on SLogic via J3.1..J3.8.

module test_gen (
    input  clk,              // 50 MHz (E2)
    output wire [7:0] j3_out // sine sample [23:16]
);

localparam [31:0] FREQ = 32'h0040_0000;   // 2^22 -> full cycle per 512 clks

reg [31:0] phase;
initial phase = 32'h0;   // simulation init; Gowin FFs power up 0, same value

always @(posedge clk)
    phase <= phase + FREQ;

wire [9:0] rom_addr = phase[31:22];

wire [17:0] sin_rom;
sine_rom_lut rom_i (.addr(rom_addr), .data(sin_rom));

// extend 18-bit signed -> 24-bit signed
wire [23:0] sample = { sin_rom, 6'b000000 };   // value << 6: 18-bit sine into 24-bit PCM field

assign j3_out = sample[23:16];

endmodule
