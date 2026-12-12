// Simulation-only PLLA model: clk25 = clk, locked immediately.
`timescale 1ns/1ps
module PLLA #(
    parameter FCLKIN = "22.5792",
    parameter CLKFB_SEL = "INTERNAL",
    parameter MDIV_SEL = 40,
    parameter ODIV0_SEL = 8,
    parameter CLKOUT0_EN = "TRUE"
) (
    output wire LOCK, CLKOUT0,
    output wire CLKOUT1, CLKOUT2, CLKOUT3, CLKOUT4, CLKOUT5, CLKOUT6, CLKFBOUT, MDRDO,
    input  wire CLKIN, CLKFB, RESET, PLLPWD, RESET_I, RESET_O,
    input  wire [2:0] PSSEL, input wire PSDIR, PSPULSE, SSCPOL, SSCON,
    input  wire [5:0] SSCMDSEL, input wire [2:0] SSCMDSEL_FRAC,
    input  wire MDCLK, input wire [1:0] MDOPC, input wire MDAINC, input wire [7:0] MDWDI
);
    assign CLKOUT0 = CLKIN;
    assign LOCK    = 1'b1;
    assign CLKOUT1 = 1'b0; assign CLKOUT2 = 1'b0; assign CLKOUT3 = 1'b0;
    assign CLKOUT4 = 1'b0; assign CLKOUT5 = 1'b0; assign CLKOUT6 = 1'b0;
    assign CLKFBOUT = 1'b0; assign MDRDO = 1'b0;
endmodule
