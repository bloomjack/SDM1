// ============================================================================
//  dac_rel_stat_top - release path (AA=0) with the image-10 MBD taps on
//  J3.33..40 UNCHANGED and a slow 3-wire status frame on J3.6..8:
//    J3.6 DATA (D0), J3.7 SCLK (D1, clk25/64 = 1.764 MHz), J3.8 FRAME (D2).
//  One 40-bit frame per fs tick, MSB first, sync bit = 1.
//  Same ports/hierarchy as dac_rel_top (u_dac), so i2s_rel.sdc still applies.
// ============================================================================
`default_nettype none

module dac_rel_stat_top (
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
    dac_top #(.AA(0), .DBG_MBD(11)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
