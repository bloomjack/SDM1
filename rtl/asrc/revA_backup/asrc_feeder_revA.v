// ============================================================================
//  asrc_feeder — final stereo path input stage
//
//  External I2S (BCK/LRCK/DIN, J3.30/J3.31/J3.32) -> asrc_rx_i2s (rev B)
//  -> asrc_core_t (x16 + ring + Lagrange, tick mode) with asrc_servo on the
//  input frame timestamps -> one L/R pair per fs tick.
//
//  stream_ok = run & locked & !timeout & !udf & !ovf & rate_ok
// ============================================================================
`default_nettype none

module asrc_feeder (
    input  wire               clk,
    input  wire               rst,
    input  wire               tick,             // fs tick (1 clk pulse)
    input  wire               bck_i,            // I2S input pins
    input  wire               lrck_i,
    input  wire               din_i,
    output wire signed [25:0] out_l,
    output wire signed [25:0] out_r,
    output wire               out_valid,
    output wire               stream_ok,
    output wire               dbg_locked,
    output wire               dbg_timeout,
    output wire               dbg_frame
);
    // ---------------- receiver ----------------
    wire signed [25:0] smp;
    wire               sv, sch, frame;
    wire [39:0]        ts;
    asrc_rx_i2s rx(.clk(clk), .rst(rst), .bck_i(bck_i), .lrck_i(lrck_i), .din_i(din_i),
        .sample(smp), .sample_valid(sv), .sample_ch(sch), .frame(frame), .ts(ts));

    // ---------------- servo ----------------
    wire        win_go, run, locked, geared, rate_ok, timeout;
    wire [15:0] n_s;
    wire [23:0] mu_s;
    wire signed [55:0] e_s, R_s;

    asrc_servo servo(.clk(clk), .rst(rst), .frame(frame), .tick(tick),
        .win_go(win_go), .n_o(n_s), .mu_o(mu_s), .run(run), .locked(locked),
        .geared(geared), .rate_ok(rate_ok), .timeout(timeout), .e_o(e_s), .R_o(R_s));

    // ---------------- core ----------------
    wire signed [25:0] yl, yr;
    wire               yv, udf, ovf, late, in_ready;
    wire signed [15:0] slack_l;
    wire [7:0]         udf_n, ovf_n;
    wire               dbg_dense;

    asrc_core_t core(.clk(clk), .rst(rst),
        .in_valid(sv), .in_data(smp), .in_ch(sch), .in_ready(in_ready),
        .tick(tick), .win_go(win_go), .n_i(n_s), .mu_i(mu_s), .err_clr(1'b0), .en(run),
        .out_l(yl), .out_r(yr), .out_valid(yv), .udf(udf), .ovf(ovf), .late(late),
        .slack_l(slack_l), .udf_n(udf_n), .ovf_n(ovf_n), .dbg_dense(dbg_dense));

    assign out_l       = yl;
    assign out_r       = yr;
    assign out_valid   = yv;
    assign stream_ok   = run & locked & !timeout & !udf & !ovf & rate_ok;
    assign dbg_locked  = locked;
    assign dbg_timeout = timeout;
    assign dbg_frame   = frame;

endmodule

`default_nettype wire
