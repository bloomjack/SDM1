// ============================================================================
//  asrc_feeder — ASRC bring-up wrapper: test NCO 48 kHz -> asrc_core_t + servo
//
//  For the first hardware step the input is a local 48 kHz generator (sine ROM at
//  ~987 Hz), fed as L/R pairs exactly like asrc_rx_i2s would deliver them. The
//  servo produces per-tick n/mu; the core returns out_l/out_r once per fs tick.
//  stream_ok = locked & run & !timeout & !udf & !ovf.
// ============================================================================
`default_nettype none

module asrc_feeder (
    input  wire               clk,
    input  wire               rst,
    input  wire               tick,             // fs tick (1 clk pulse)
    output wire signed [25:0] out_l,
    output wire signed [25:0] out_r,
    output wire               out_valid,
    output wire               stream_ok,
    output wire               dbg_locked,
    output wire               dbg_timeout
);
    // ---------------- test source: 48 kHz sine (~987 Hz) ----------------
    reg [11:0] tin;
    always @(posedge clk) tin <= (tin == 12'd2351) ? 12'd0 : tin + 12'd1;
    wire in_tick = (tin == 12'd0);

    reg  [9:0] nco;
    wire [17:0] rom;
    sine_rom_lut rom48(.addr(nco), .data(rom));
    always @(posedge clk) if (in_tick) nco <= nco + 10'd21;      // 21/1024 * 48k ~ 984 Hz

    reg  signed [25:0] smp;
    reg  [1:0] ps;                       // 0 idle, 1 send L, 2 send R
    reg        frame_r;
    wire       in_ready;
    wire       accept = (ps != 2'd0) && in_ready;
    wire       in_valid = (ps != 2'd0);
    wire       in_ch    = (ps == 2'd2);
    always @(posedge clk) begin
        if (rst) begin
            ps <= 2'd0; frame_r <= 1'b0; smp <= 26'sd0;
        end else begin
            frame_r <= 1'b0;
            if (in_tick && ps == 2'd0) begin
                ps  <= 2'd1;
                smp <= {rom, 8'b0};
            end
            if (accept) begin
                if (ps == 2'd1) ps <= 2'd2;
                else begin ps <= 2'd0; frame_r <= 1'b1; end
            end
        end
    end

    // ---------------- servo ----------------
    wire        win_go, run, locked, geared, rate_ok, timeout;
    wire [15:0] n_s;
    wire [23:0] mu_s;
    wire signed [55:0] e_s, R_s;

    asrc_servo servo(.clk(clk), .rst(rst), .frame(frame_r), .tick(tick),
        .win_go(win_go), .n_o(n_s), .mu_o(mu_s), .run(run), .locked(locked),
        .geared(geared), .rate_ok(rate_ok), .timeout(timeout), .e_o(e_s), .R_o(R_s));

    // ---------------- core ----------------
    wire signed [25:0] yl, yr;
    wire               yv, udf, ovf, late;
    wire signed [15:0] slack_l;
    wire [7:0]         udf_n, ovf_n;
    wire               dbg_dense;

    asrc_core_t core(.clk(clk), .rst(rst),
        .in_valid(in_valid), .in_data(smp), .in_ch(in_ch), .in_ready(in_ready),
        .tick(tick), .win_go(win_go), .n_i(n_s), .mu_i(mu_s), .err_clr(1'b0), .en(run),
        .out_l(yl), .out_r(yr), .out_valid(yv), .udf(udf), .ovf(ovf), .late(late),
        .slack_l(slack_l), .udf_n(udf_n), .ovf_n(ovf_n), .dbg_dense(dbg_dense));

    assign out_l      = yl;
    assign out_r      = yr;
    assign out_valid  = yv;
    assign stream_ok  = run & locked & !timeout & !udf & !ovf & rate_ok;
    assign dbg_locked = locked;
    assign dbg_timeout = timeout;

endmodule

`default_nettype wire
