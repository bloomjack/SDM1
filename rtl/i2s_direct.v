// ============================================================================
//  i2s_direct — external I2S input stage for the ASRC-free path (2026-12-16)
//
//  I2S (Philips) -> asrc_rx_i2s -> fs-ratio detector -> decimator -> fs_out samples
//  (fs_out = 44.1 / 48 kHz family, fixed by the PLL: clk_sys = 5 x MCLK = 2560 x fs_out).
//
//  There is NO sample-rate conversion: the MCLK provided by the board is 512 x fs_out
//  (22.5792 MHz for the 44.1 family, 24.576 MHz for the 48 family) and the source must
//  be in the same family.  The only rate choice is how many input samples make one
//  output sample:
//
//    dsel = 1  fs_in = 1 x fs_out  (44.1 / 48 kHz)        bypass
//    dsel = 2  fs_in = 2 x fs_out  (88.2 / 96 kHz)        HB255 (255-tap halfband)
//    dsel = 4  fs_in = 4 x fs_out  (176.4 / 192 kHz)      HB255 -> HB255
//
//  The ratio is measured in clk25 cycles between LRCK frame pulses: one fs_out period
//  is 2560 clk (5 x 512), so a frame period of 2560 / 1280 / 640 clk means x1 / x2 / x4
//  in either family.  LOCK_FRAMES identical classifications are needed before dsel is
//  changed; a change stretches a local reset over the receiver and both halfbands and
//  drops stream_ok (the fade logic mutes).
//
//  stream_ok is REGISTERED: ok_raw & hysteresis of UP_FRAMES (10 ms at 44.1 kHz);
//  ok_raw = dsel valid & current period matches dsel & !timeout & !slot_err & !hb_err.
//  timeout: no frame for TMO_CLK clk (about 5 ms) -> stream lost.
//  ----------------------------------------------------------------------------
//  out_data/out_valid/out_ch are the fs_out sample strobes (Q1.25, 26 bit).  The top
//  latches them into a held L/R pair and feeds dt_chain at the free-running fs tick,
//  so a stream loss turns into sample-and-hold (the fade ramp then acts on audio).
// ============================================================================
`default_nettype none

module i2s_direct #(
    parameter integer DEGLITCH    = 0,        // 1 = 3-clk deglitcher on BCK/LRCK/DIN
    parameter integer LOCK_FRAMES = 8,        // identical frame periods before dsel changes
    parameter integer UP_FRAMES   = 441,      // 10 ms of continuous ok before stream_ok opens
    parameter [24:0]  TMO_CLK     = 25'd565000 // ~5 ms @ 112.896 MHz without a frame
) (
    input  wire               clk,
    input  wire               rst,
    // I2S pins (J3.30/31/32)
    input  wire               bck_i,
    input  wire               lrck_i,
    input  wire               din_i,
    // decimated stream to the top (Q1.25, one strobe per channel per fs_out sample)
    output wire signed [25:0] out_data,
    output wire               out_valid,
    output wire               out_ch,
    // supervision
    output reg                stream_ok,
    output reg  [1:0]         dsel,            // 0 invalid, 1 = x1, 2 = x2, 3 = x4
    output wire               fs_ok,
    output wire               timeout,
    output wire               slot_err_o
);
    // ---------------- receiver ------------------------------------------------
    wire signed [25:0] smp;
    wire               sv, sch, frame, slot_err;
    wire [39:0]        ts;
    reg  [2:0]         mrq;                    // local reset stretch after a dsel change
    reg                dchg;
    wire               drst = rst | (mrq != 3'd0);

    always @(posedge clk) begin
        if (rst)         mrq <= 3'd0;
        else if (dchg)   mrq <= 3'd7;
        else if (mrq != 3'd0) mrq <= mrq - 3'd1;
    end

    asrc_rx_i2s #(.DEGLITCH(DEGLITCH)) rx (
        .clk(clk), .rst(drst),
        .bck_i(bck_i), .lrck_i(lrck_i), .din_i(din_i),
        .sample(smp), .sample_valid(sv), .sample_ch(sch),
        .frame(frame), .ts(ts), .slot_err(slot_err)
    );

    // ---------------- fs-ratio detector ---------------------------------------
    // frame period in clk25: 112.896 MHz / 44.1 kHz = 2560 (same 2560 at 48 kHz with
    // 122.88 MHz).  +-5 % windows; anything else is "no valid fs".
    reg  [15:0] ts_prev16;
    reg  [1:0]  cls_last, cls_q;
    reg  [3:0]  cls_cnt;
    wire [15:0] per16 = ts[15:0] - ts_prev16;
    wire [1:0]  cls   = (per16 >= 16'd2432 && per16 <= 16'd2688) ? 2'd1 :   // x1: 2560
                        (per16 >= 16'd1216 && per16 <= 16'd1344) ? 2'd2 :   // x2: 1280
                        (per16 >= 16'd608  && per16 <= 16'd672)  ? 2'd3 :   // x4: 640
                                                                   2'd0;
    wire [3:0]  lock_n = (LOCK_FRAMES > 15) ? 4'd15 : LOCK_FRAMES[3:0];

    always @(posedge clk) begin
        if (rst) begin
            ts_prev16 <= 16'd0; cls_last <= 2'd0; cls_q <= 2'd0;
            cls_cnt <= 4'd0; dsel <= 2'd0; dchg <= 1'b0;
        end else begin
            dchg <= 1'b0;
            if (dchg) begin
                // the receiver and halfbands are being reset: start the measurement over
                ts_prev16 <= 16'd0; cls_last <= 2'd0; cls_q <= 2'd0; cls_cnt <= 4'd0;
            end else if (frame) begin
                ts_prev16 <= ts[15:0];
                cls_q     <= cls;
                if (cls == 2'd0) begin
                    cls_last <= 2'd0;
                    cls_cnt  <= 4'd0;
                end else begin
                    if (cls == cls_last) begin
                        if (cls_cnt != 4'd15) cls_cnt <= cls_cnt + 4'd1;
                    end else begin
                        cls_cnt <= 4'd1;
                    end
                    cls_last <= cls;
                    if (cls_cnt >= lock_n - 4'd1 && cls != dsel) begin
                        dsel    <= cls;
                        dchg    <= 1'b1;
                        cls_cnt <= 4'd0;
                    end
                end
            end
        end
    end

    // ---------------- decimator: HB255 x0 / x1 / x2 ---------------------------
    wire signed [25:0] h1_d, h2_d;
    wire               h1_v, h1_ch, h2_v, h2_ch, h1_err, h2_err;

    asrc_hb255 hb1 (
        .clk(clk), .rst(drst),
        .in_valid(sv && (dsel != 2'd1)), .in_ch(sch), .in_data(smp),
        .out_valid(h1_v), .out_ch(h1_ch), .out_data(h1_d), .err(h1_err)
    );
    asrc_hb255 hb2 (
        .clk(clk), .rst(drst),
        .in_valid(h1_v && (dsel == 2'd3)), .in_ch(h1_ch), .in_data(h1_d),
        .out_valid(h2_v), .out_ch(h2_ch), .out_data(h2_d), .err(h2_err)
    );

    assign out_data  = (dsel == 2'd2) ? h1_d  : (dsel == 2'd3) ? h2_d  : smp;
    assign out_valid = (dsel == 2'd1) ? sv    : (dsel == 2'd2) ? h1_v  :
                       (dsel == 2'd3) ? h2_v  : 1'b0;
    assign out_ch    = (dsel == 2'd2) ? h1_ch : (dsel == 2'd3) ? h2_ch : sch;

    // ---------------- supervision ---------------------------------------------
    reg  [24:0] tmo_cnt;
    reg         timeout_r;
    always @(posedge clk) begin
        if (drst) begin
            tmo_cnt <= 25'd0; timeout_r <= 1'b0;
        end else if (frame) begin
            tmo_cnt <= 25'd0; timeout_r <= 1'b0;
        end else if (tmo_cnt != TMO_CLK) begin
            tmo_cnt <= tmo_cnt + 25'd1;
        end else begin
            timeout_r <= 1'b1;
        end
    end

    wire hb_err = ((dsel == 2'd2) && h1_err) || ((dsel == 2'd3) && (h1_err || h2_err));
    assign fs_ok      = (dsel != 2'd0) && (cls_q == dsel) && !slot_err;
    assign timeout    = timeout_r;
    assign slot_err_o = slot_err;
    wire   ok_raw     = fs_ok && !timeout_r && !slot_err && !hb_err;

    reg [15:0] upcnt;
    always @(posedge clk) begin
        if (rst || drst) begin
            stream_ok <= 1'b0; upcnt <= 16'd0;
        end else if (!ok_raw) begin
            stream_ok <= 1'b0; upcnt <= 16'd0;
        end else if (!stream_ok && frame) begin
            if (upcnt >= UP_FRAMES - 1) stream_ok <= 1'b1;
            else                        upcnt <= upcnt + 16'd1;
        end
    end

endmodule

`default_nettype wire
