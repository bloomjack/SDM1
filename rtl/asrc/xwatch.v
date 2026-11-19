// xwatch - reports the FIRST time a signal becomes X/Z after reset (verifier, 2026-11-19).
// Put one instance per suspect signal in the asrc_top testbench, ordered along the path:
//   xwatch #(.W(26), .NAME("y3"))   xw_y3  (.clk(clk), .en(!rst), .v(dut.y3));
//   xwatch #(.W(1),  .NAME("v3"))   xw_v3  (.clk(clk), .en(!rst), .v(dut.v3));
// The earliest message in time is the origin; everything after it is propagation.
`timescale 1ns/1ps
module xwatch #(parameter integer W = 1, parameter NAME = "sig") (
    input wire clk, input wire en, input wire [W-1:0] v);
    reg seen = 1'b0;
    always @(posedge clk)
        if (en && !seen && ((^v) === 1'bx)) begin
            seen <= 1'b1;
            $display("[%0t] XWATCH first X/Z on %s = %b", $time, NAME, v);
        end
endmodule
