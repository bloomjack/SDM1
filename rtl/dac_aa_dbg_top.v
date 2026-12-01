// LA test top: AA enabled, and J3.33..40 carry the MBD bus L (BCK + L1..L7) instead
// of the status flags, so the logic analyzer (J3 first/last 8 pins) can capture the
// ASRC I2S input echo (J3.1..3) and the MBD output of channel L on the same header.
`default_nettype none

module dac_aa_dbg_top (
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
    dac_top #(.MONITOR(0), .AA(1), .DBG_MBD(1)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
