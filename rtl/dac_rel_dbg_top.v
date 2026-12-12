// ============================================================================
//  dac_rel_dbg_top — release path (AA=0, no PCM5102A monitor) with the MBD tap on
//  J3.33..40 (DBG_MBD=1), for measuring the REAL release output on the bench:
//  J3.33 = BCK_L 5.6448 MHz, J3.34..40 = L1..L7 (LSB first). The DAC buses J4/J6
//  keep carrying the same MBD. Same ports and hierarchy as dac_rel_top (u_dac), so
//  the hierarchical constraints in i2s_rel.sdc (u_dac/clk25) still apply.
// ============================================================================
`default_nettype none

module dac_rel_dbg_top (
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
    dac_top #(.AA(0), .DBG_MBD(1)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
