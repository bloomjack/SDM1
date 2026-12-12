// ============================================================================
//  asrc_feeder — final stereo path input stage                 rev B (verifier)
//
//  External I2S -> asrc_rx_i2s (rev B) -> asrc_core_t (tick mode) + asrc_servo (rev B)
//  -> one L/R pair per fs tick.
//
//  stream_ok (REGISTERED, it feeds the fade logic and the data mux in dac_top):
//    ok_raw = run & locked & (geared | !USE_GEARED) & !timeout & rate_ok & fs_ok
//             & !udf & !ovf & !late & !rx_ovf & !slot_err
//    falls on the clock after ok_raw falls; rises only after ok_raw has been 1 for UP_TICKS
//    fs ticks (hysteresis).
//  fs_ok : DPC (16/P*2^40) within [DPC_MIN, DPC_MAX]  -> fs_in 32.8..200 kHz (rev 3 core
//          has no pre-decimation; 96 kHz must stay muted).
//  rx_ovf: a received word arrived while the cascade was not ready (word lost) - sticky,
//          cleared on the next servo preset (rising edge of run).
//
//  rev B vs rev A: stream_ok was combinational (DPC -> R0 -> rate_ok -> stream_ok ->
//  dac_top mux -> dt_chain DSP, 13 levels, Fmax 75.9 MHz); no fs range, no lost-word
//  detection, no late/slot_err, no hysteresis.
// ============================================================================
`default_nettype none

module asrc_feeder #(
    parameter integer USE_GEARED = 0,            // open at lock; gear switch runs in the background
    parameter integer UP_TICKS   = 441,          // 10 ms of continuous ok before opening
    parameter [35:0]  DPC_MIN    = 36'd4900000000,   // ~32.8 kHz
    parameter [35:0]  DPC_MAX    = 36'd32000000000,  // ~200 kHz (covers 176.4/192)
    // servo parameters (hardware defaults; a tb may shorten them)
    parameter integer LOCK_N     = 2205,
    parameter integer GEAR_N     = 88200,
    parameter integer ACQ_LOG2   = 9,
    parameter integer AA         = 0,            // 1 = anti-aliasing: two windows + HB255 88.2->44.1
    parameter integer I2S_DEGLITCH = 0          // 1 = 3-clk deglitcher on BCK/LRCK/DIN (debug)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               tick,             // fs tick (1 clk pulse)
    input  wire               bck_i,            // I2S input pins
    input  wire               lrck_i,
    input  wire               din_i,
    output wire signed [25:0] out_l,
    output wire signed [25:0] out_r,
    output wire               out_valid,
    output reg                stream_ok,
    output wire               dbg_locked,
    output wire               dbg_timeout,
    output wire               dbg_frame,
    output wire               dbg_slow,          // diagnostic: measured fs < ~46 kHz
    output wire        [15:0] dbg_status         // {ok_raw,run,locked,geared,timeout,rate_ok,
                                                 //  fs_ok,udf,ovf,late,rx_ovf,slot_err,4'b0}
);
    wire               drst;       // local datapath reset on a mode change
    reg                wdt;        // 1-clk watchdog reset pulse
    // ---------------- receiver ----------------
    wire signed [25:0] smp;
    wire               sv, sch, frame, slot_err;
    wire [39:0]        ts;
    asrc_rx_i2s #(.DEGLITCH(I2S_DEGLITCH)) rx(.clk(clk), .rst(drst), .bck_i(bck_i), .lrck_i(lrck_i), .din_i(din_i),
        .sample(smp), .sample_valid(sv), .sample_ch(sch), .frame(frame), .ts(ts),
        .slot_err(slot_err));

    wire               in_ready;   // chain readiness (declared early for the handshake)
    // ---------------- 2:1 decimating front-end for fs > ~125 kHz ----------------
    wire               d2b_valid, d2b_ch;
    wire signed [25:0] d2b_data;
    asrc_dec2 dec2(.clk(clk), .rst(drst), .in_valid(sv), .in_data(smp), .in_ch(sch),
        .out_valid(d2b_valid), .out_data(d2b_data), .out_ch(d2b_ch), .out_ready(in_ready));

    // rev H7f: a 16-bit modular interval is enough (frame period < 65536 clk at any
    // supported fs: 2560 clk at 44.1k, ~588 at 192k). The 40-bit subtract+compare was
    // the second worst path (rx/ts -> fhi/flo CE, 7.95 ns).
    reg  [15:0] ts_prev16;
    reg  [5:0]  fhi, flo;
    reg         dmode;          // 1 = decimate by 4 (176.4/192k family)
    reg         frame2;
    always @(posedge clk) begin
        if (rst) begin
            ts_prev16 <= 16'd0; fhi <= 6'd0; flo <= 6'd0; dmode <= 1'b0;
        end else begin
            if (frame) begin
                ts_prev16 <= ts[15:0];
                if ((ts[15:0] - ts_prev16) < 16'd900) begin
                    if (fhi != 6'd63) fhi <= fhi + 6'd1; flo <= 6'd0;
                end else if ((ts[15:0] - ts_prev16) > 16'd1000) begin
                    if (flo != 6'd63) flo <= flo + 6'd1; fhi <= 6'd0;
                end else begin fhi <= 6'd0; flo <= 6'd0; end
                if (fhi == 6'd63) dmode <= 1'b1;
                if (flo == 6'd63) dmode <= 1'b0;
            end
        end
    end
    wire               mx_valid = dmode ? d2b_valid : sv;
    wire signed [25:0] mx_data  = dmode ? d2b_data  : smp;
    wire               mx_ch    = dmode ? d2b_ch    : sch;
    wire               mx_frame = dmode ? frame2    : frame;

    // the decimated frame must be aligned to the data actually entering the core:
    // count accepted dec2 words, pulse on every completed L/R pair
    reg         tr_half;
    always @(posedge clk) begin
        frame2 <= 1'b0;
        if (rst) begin
            tr_half <= 1'b0;
        end else if (d2b_valid && in_ready) begin
            tr_half <= ~tr_half;
            if (tr_half) frame2 <= 1'b1;
        end
    end

    // a mode change invalidates the servo phase/rate estimate AND the ring write
    // counter origin: restart the datapath locally so both start aligned
    reg         dmode_q;
    reg  [2:0]  mrq;
    always @(posedge clk) begin
        if (rst) begin
            dmode_q <= 1'b0; mrq <= 3'd0;
        end else begin
            dmode_q <= dmode;
            if (dmode != dmode_q) mrq <= 3'd7;
            else if (mrq != 3'd0) mrq <= mrq - 3'd1;
        end
    end
    assign drst = rst | (mrq != 3'd0) | wdt;
    wire               mx_frame_s = mx_frame;

    // ---------------- servo ----------------
    wire        win_go, run, locked, geared, rate_ok, timeout;
    wire [15:0] n_s;
    wire [23:0] mu_s;
    wire [15:0] n2_s;
    wire [23:0] mu2_s;
    wire [35:0] dpc;
    wire signed [55:0] e_s, R_s;
    asrc_servo #(.LOCK_N(LOCK_N), .GEAR_N(GEAR_N), .ACQ_LOG2(ACQ_LOG2)) servo(
        .clk(clk), .rst(drst), .frame(mx_frame_s), .tick(tick),
        .win_go(win_go), .n_o(n_s), .mu_o(mu_s), .n2_o(n2_s), .mu2_o(mu2_s), .run(run), .locked(locked),
        .geared(geared), .rate_ok(rate_ok), .timeout(timeout), .e_o(e_s), .R_o(R_s),
        .dpc_o(dpc));

    // ---------------- core ----------------
    wire signed [25:0] yl_c, yr_c, yl2_c, yr2_c;
    wire               yv_c, yv2_c, udf, ovf, late;
    wire signed [15:0] slack_l;
    wire [7:0]         udf_n, ovf_n;
    wire               dbg_dense;
    asrc_core_t #(.TWO_WIN(AA)) core(.clk(clk), .rst(drst),
        .in_valid(mx_valid), .in_data(mx_data), .in_ch(mx_ch), .in_ready(in_ready),
        .tick(tick), .win_go(win_go), .n_i(n_s), .mu_i(mu_s), .n2_i(n2_s), .mu2_i(mu2_s),
        .err_clr(1'b0), .en(run),
        .out_l(yl_c), .out_r(yr_c), .out_valid(yv_c),
        .out_l2(yl2_c), .out_r2(yr2_c), .out_valid2(yv2_c),
        .udf(udf), .ovf(ovf), .late(late),
        .slack_l(slack_l), .udf_n(udf_n), .ovf_n(ovf_n), .dbg_dense(dbg_dense));

    // ---------------- AA: 88.2 kHz stream -> HB255 -> 44.1 kHz pairs ----------------
    // Per tick the core presents two pairs (window1 on out_l/out_r, window2 on
    // out_l2/out_r2). They are fed to the halfband in the per-channel order w1, w2
    // (4 clocks), so every 2nd sample of a channel triggers one job: one 44.1 kHz
    // result per channel per tick. The L/R results are paired and presented at the
    // next tick (alignment with the tick latch in dac_top is preserved).
    wire signed [25:0] hb_in_data;
    wire               hb_in_valid, hb_in_ch;
    wire signed [25:0] hb_out_data;
    wire               hb_out_valid, hb_out_ch, hb_err;
    reg  signed [25:0] q0, q1, q2, q3;
    reg  [1:0]         ph;
    reg                feed;
    reg  signed [25:0] pair_l, pair_r;
    reg                pair_v;
    reg  signed [25:0] hold_l, hold_r;
    reg                hold_ok;

    generate if (AA) begin : g_aa
        asrc_hb255 hb(.clk(clk), .rst(drst),
            .in_valid(hb_in_valid), .in_ch(hb_in_ch), .in_data(hb_in_data),
            .out_valid(hb_out_valid), .out_ch(hb_out_ch), .out_data(hb_out_data), .err(hb_err));
    end else begin : g_noaa
        assign hb_out_valid = 1'b0;
        assign hb_out_ch    = 1'b0;
        assign hb_out_data  = 26'sd0;
        assign hb_err       = 1'b0;
    end endgenerate

    assign hb_in_valid = feed;
    assign hb_in_ch    = (ph >= 2'd2);
    assign hb_in_data  = (ph == 2'd0) ? q0 : (ph == 2'd1) ? q1 : (ph == 2'd2) ? q2 : q3;

    always @(posedge clk) begin
        if (drst) begin
            ph <= 2'd0; feed <= 1'b0; pair_v <= 1'b0; hold_ok <= 1'b0;
            q0 <= 26'sd0; q1 <= 26'sd0; q2 <= 26'sd0; q3 <= 26'sd0;
            pair_l <= 26'sd0; pair_r <= 26'sd0; hold_l <= 26'sd0; hold_r <= 26'sd0;
        end else begin
            // rev P4a: the core updates out_l/out_l2/out_valid ON the tick edge, so a
            // consumer sampling at that same edge still sees the PREVIOUS window and a
            // 'tick && yv_c' condition can never be true (out_valid is a 1-clk pulse one
            // clock AFTER the tick). Capture on yv_c alone: out_valid and the four data
            // registers change together, so this is the window the core just presented.
            if (yv_c) begin                          // two pairs of the completed window
                q0 <= yl_c; q1 <= yl2_c; q2 <= yr_c; q3 <= yr2_c;
                ph <= 2'd0; feed <= 1'b1;
            end else if (feed) begin
                if (ph == 2'd3) feed <= 1'b0;
                else ph <= ph + 2'd1;
            end
            if (hb_out_valid) begin
                if (!hb_out_ch) pair_l <= hb_out_data;
                else begin pair_r <= hb_out_data; pair_v <= 1'b1; end
            end
            if (tick) begin                          // present the pair from the previous tick
                hold_l <= pair_l; hold_r <= pair_r; hold_ok <= pair_v;
                pair_v <= 1'b0;
            end
        end
    end

    assign out_l      = AA ? hold_l : yl_c;
    assign out_r      = AA ? hold_r : yr_c;
    assign out_valid  = AA ? hold_ok : yv_c;

    // ---------------- supervision (all registered) ----------------
    reg        fs_ok, rx_ovf, run_q, ok_raw;
    reg [15:0] upcnt;
    reg [24:0] badc;
    // a single sticky fault would mute forever: self-reset after 200 ms of
    // ok_raw=0 while the servo runs on a live stream
    always @(posedge clk) begin
        if (rst) begin
            badc <= 25'd0; wdt <= 1'b0;
        end else if (!ok_raw && run && !timeout) begin
            if (badc >= 25'd22579200) begin wdt <= 1'b1; badc <= 25'd0; end
            else begin wdt <= 1'b0; badc <= badc + 25'd1; end
        end else begin
            badc <= 25'd0; wdt <= 1'b0;
        end
    end
    always @(posedge clk) begin
        if (rst) begin
            fs_ok <= 1'b0; rx_ovf <= 1'b0; run_q <= 1'b0; ok_raw <= 1'b0;
            upcnt <= 16'd0; stream_ok <= 1'b0;
        end else begin
            run_q  <= run;
            fs_ok  <= (dpc >= DPC_MIN) && (dpc <= DPC_MAX);
            if (run && !run_q)       rx_ovf <= 1'b0;           // cleared on every preset
            else if (!dmode && sv && !in_ready) rx_ovf <= 1'b1;  // bypass word lost
            ok_raw <= run & locked & (geared | (USE_GEARED == 0)) & !timeout & rate_ok & fs_ok
                      & !udf & !ovf & !late & !rx_ovf & !slot_err;
            if (!ok_raw) begin
                stream_ok <= 1'b0; upcnt <= 16'd0;
            end else if (!stream_ok && tick) begin
                if (upcnt >= UP_TICKS[15:0] - 16'd1) stream_ok <= 1'b1;
                upcnt <= upcnt + 16'd1;
            end
        end
    end

    assign dbg_locked  = locked;
    assign dbg_timeout = timeout;
    assign dbg_frame   = frame;
    assign dbg_slow    = (dpc > 36'd7100000000);   // 44.1k: 6.87e9, 48k: 7.47e9
    assign dbg_status  = {ok_raw, run, locked, geared, timeout, rate_ok, fs_ok,
                          udf, ovf, late, rx_ovf, slot_err, {1'b0, 1'b0, 1'b0, dmode}};

endmodule

`default_nettype wire
