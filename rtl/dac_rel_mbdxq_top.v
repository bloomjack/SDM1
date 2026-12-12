// ============================================================================
//  dac_rel_mbdxq_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_mbdxq_top (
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
    dac_top #(.AA(0), .DBG_MBD(10)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
