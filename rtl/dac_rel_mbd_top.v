// ============================================================================
//  dac_rel_mbd_top - release datapath (AA=0) with FULL MBD observability:
//    J3.33..40 = BCK_L, L1..L7 (5.6448 MHz code stream, BCK on D14)
//    J3.6/7/8  = 40-bit status frame (DATA/SCLK/FRAME)
//  DBG_MBD=13 (BCK+data taps and the status shifter); taps use the CST slew
//  settings (DRIVE=4, SLEW_RATE=SLOW) so the 5.6 MHz bus does not corrupt LRCK.
// ============================================================================
`default_nettype none

module dac_rel_mbd_top (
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
    dac_top #(.AA(0), .DBG_MBD(13), .I2S_DEGLITCH(1)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
