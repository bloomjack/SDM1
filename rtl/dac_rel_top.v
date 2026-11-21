// ============================================================================
//  dac_rel_top — release top for the AK4499EX path: MBD only, no PCM5102A monitor.
//
//  The bench build (dac_bench.gprj, top = dac_top) keeps MONITOR=1: cic128 R=32 x2 +
//  pcm_mon + i2s_tx drive J3.13..15 and give the only audio output on the bench until
//  the AK4499EX board is on the table. The release build (dac.gprj, top = dac_rel_top)
//  instantiates dac_top with MONITOR=0: the whole monitor branch is pruned, J3.13..15
//  are tied low, and the freed DSP/BSRAM/LUT budget goes to dec2 27-bit and HB191.
//
//  No logic here on purpose: same ports as dac_top so dac.cst applies unchanged.
// ============================================================================
`default_nettype none

module dac_rel_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg
);
    dac_top #(.MONITOR(0)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg)
    );
endmodule

`default_nettype wire
