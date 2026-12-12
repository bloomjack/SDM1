// ============================================================================
//  dac_rel_qstat_top - release datapath (AA=0) with the 3-wire status frame on
//  J3.6/7/8 (DATA/SCLK/FRAME) and the J3.33..40 taps kept STATIC (0).
//  Purpose: observe the ASRC/fade/fault state without any fast switching on the
//  debug pins, to separate tap-bus coupling from the input path itself.
// ============================================================================
`default_nettype none

module dac_rel_qstat_top (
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
    dac_top #(.AA(0), .DBG_MBD(12)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
