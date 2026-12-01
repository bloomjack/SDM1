// AA release top: same path and hierarchy as dac_rel_top (u_dac = dac_top), with
// the anti-aliasing stage enabled (two Lagrange windows -> HB255 88.2->44.1).
// Keeping the single u_dac level matches i2s_rel.sdc (u_dac/clk25, u_dac/lock_s[1]).
`default_nettype none

module dac_aa_top (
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
    dac_top #(.MONITOR(0), .AA(1), .DBG_MBD(0)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
