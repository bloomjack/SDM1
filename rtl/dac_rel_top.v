// ============================================================================
//  dac_rel_top — release top: fixed dual-mono MBD, no PCM5102A monitor.
//  bus A (L) on J4, bus B (R) on J6, CSN_A J3.18, CSN_B J5.5; one DAC populated =
//  mono build (bus A), two = dual-mono. No mode strap, no stereo DDR.
// ============================================================================
`default_nettype none

module dac_rel_top #(
    parameter integer AA = 0,
    parameter integer DBG_MBD = 0
) (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.MONITOR(0), .AA(AA), .DBG_MBD(DBG_MBD)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
