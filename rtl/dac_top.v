// ============================================================================
//  dac_top — 112.896 MHz build: NCO -> dt_chain (stereo) -> 2x cic128 -> i2s_tx (PCM5102A)
//                                                    \-> mbd_out (AK4499EX, mono L) + spi_init
//  fs = 112.896 MHz / 2560 = 44.1 kHz; modulator 5.6448 MHz per channel (dt_chain MS=10, L/R slots);
//  I2S BCK = 112.896/40 = 2.8224 MHz (64 fs); MBD BCK = 112.896/20 = 5.6448 MHz (128 fs, OSR128).
//
//  rev B (verifier, 2026-11-18):
//   * pend_l/pend_r cleared for the WRONG channel in rev A (L fed continuously, R never);
//     set-on-fs_tick now has priority over clear;
//   * mbd_out HALF 20 -> 10: AK4499EX OSR128 needs BCK 5..6.912 MHz, MCLK:BCK = 2 or 4;
//   * spi_init HP 4 -> 14: CCLK 14.1 MHz -> 4.03 MHz (datasheet max 5 MHz).
//
//  rev G (verifier, 2026-11-19), MUTEN FSM:
//   * new state M_FLUSH: after gain=0 MUTEN stays high FLUSH_TICKS=128 fs (2.9 ms) so the
//     zeros reach the pins (measured drain ~1.5 ms; rev F cut the DAC at -4.5 dB -> click);
//   * M_MUTED hold counts fs_tick, not clocks: MUTEN low >= 8 fs = 181 us (rev F: ~4 us
//     possible, DS p.35 requires >= 100 us);
//   * stream_ok return during FLUSH -> FADEIN without toggling MUTEN.
// ============================================================================
`default_nettype none

module dac_top (
    input  wire       clk,
    input  wire       i2s_bck,     // I2S input from the transport (J3.30)
    input  wire       i2s_lrck,    //                              (J3.31)
    input  wire       i2s_din,     //                              (J3.32)
    output wire [7:0] j3_out,
    output wire [27:0] j3_hi       // J3.13 .. J3.40
);
    wire gw_gnd = 1'b0;
    wire clk25, pll_lock;

    PLLA pll_i (
        .LOCK(pll_lock), .CLKOUT0(clk25),
        .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(), .MDRDO(),
        .CLKIN(clk), .CLKFB(gw_gnd), .RESET(gw_gnd), .PLLPWD(gw_gnd), .RESET_I(gw_gnd), .RESET_O(gw_gnd),
        .PSSEL({3{gw_gnd}}), .PSDIR(gw_gnd), .PSPULSE(gw_gnd), .SSCPOL(gw_gnd), .SSCON(gw_gnd),
        .SSCMDSEL({6{gw_gnd}}), .SSCMDSEL_FRAC({3{gw_gnd}}),
        .MDCLK(gw_gnd), .MDOPC({2{gw_gnd}}), .MDAINC(gw_gnd), .MDWDI({8{gw_gnd}})
    );
    defparam pll_i.FCLKIN = "22.5792";
    defparam pll_i.CLKFB_SEL = "INTERNAL";
    defparam pll_i.MDIV_SEL = 40;       // VCO 903.168 MHz
    defparam pll_i.ODIV0_SEL = 8;       // 112.896 MHz fabric
    defparam pll_i.CLKOUT0_EN = "TRUE";

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    // ---- NCO removed: final path is external I2S -> ASRC ----

    reg  [11:0] tick;                   // fs = clk25/2560 = 44.1 kHz
    wire        fs_tick = (tick == 12'd0);
    reg         pend_l, pend_r;
    reg  signed [23:0] asrc_l_r, asrc_r_r;      // ASRC outputs latched at fs_tick
    wire signed [25:0] asrc_l, asrc_r;
    wire               asrc_valid;
    wire        [15:0] dbg_status;
    wire               dbg_slow;

    wire               pcm_ready;
    wire signed [7:0]  k_out;
    wire               k_valid, k_ch;

    // ---- digital fade + stream supervision (rev F) -------------------------
    // gain 0.668 is a register now: it ramps 0..87556 so that a stream loss/re-acquire
    // never produces a step. stream_ok is the ASRC detector output; until the ASRC
    // exists it is tied to 1 (the NCO always has data).
    localparam [17:0] GAIN_NOM  = 18'd87556;   // 0.668 in Q1.17
    localparam [17:0] GAIN_STEP = 18'd995;     // full ramp in ~88 fs ticks = 2 ms
    reg  [17:0] gain_r;
    wire        stream_ok;                 // from asrc_feeder
    reg  [2:0]  mst;
    reg [15:0]  hold_cnt;
    reg         muten_r;

    always @(posedge clk25) begin
        if (rst) begin
            gain_r    <= 18'd0;
        end else begin
            if (fs_tick) begin
                if (stream_ok && (mst == 3'd2 || mst == 3'd3)) begin   // FADEIN/IDLE
                    if (gain_r > GAIN_NOM - GAIN_STEP) gain_r <= GAIN_NOM;
                    else                                gain_r <= gain_r + GAIN_STEP;
                end else if (!stream_ok) begin                     // FADEOUT
                    if (gain_r < GAIN_STEP) gain_r <= 18'd0;
                    else                    gain_r <= gain_r - GAIN_STEP;
                end
            end
        end
    end

    wire               feed_ch    = ~pend_l;                    // L first, then R
    wire               feed_valid = (pend_l | pend_r) & pcm_ready;
    wire signed [23:0] feed_pcm   = feed_ch ? (stream_ok ? asrc_r_r : 24'sd0)
                                            : (stream_ok ? asrc_l_r : 24'sd0);

    asrc_feeder af(.clk(clk25), .rst(rst), .tick(fs_tick),
        .bck_i(i2s_bck), .lrck_i(i2s_lrck), .din_i(i2s_din),
        .out_l(asrc_l), .out_r(asrc_r), .out_valid(asrc_valid), .stream_ok(stream_ok),
        .dbg_locked(), .dbg_timeout(), .dbg_frame(), .dbg_slow(dbg_slow), .dbg_status(dbg_status));

    dt_chain #(.MS(10)) chain (
        .clk(clk25), .rst(rst),
        .pcm_valid(feed_valid), .pcm_ch(feed_ch), .pcm(feed_pcm), .gain(gain_r),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(), .dbg_ich(), .dbg_xint(), .dbg_v0(), .dbg_v1()
    );

    always @(posedge clk25) begin
        if (rst) begin
            tick <= 12'd0; pend_l <= 1'b0; pend_r <= 1'b0;
            asrc_l_r <= 24'sd0; asrc_r_r <= 24'sd0;
        end else begin
            tick <= (tick == 12'd2559) ? 12'd0 : tick + 12'd1;
            // rev B: clear the channel that was actually fed (feed_ch=0 -> L), set wins
            pend_l <= fs_tick | (pend_l & ~(feed_valid & ~feed_ch));
            pend_r <= fs_tick | (pend_r & ~(feed_valid &  feed_ch));
            if (fs_tick) begin
                asrc_l_r <= asrc_l[25:2];          // Q1.25 -> Q1.23
                asrc_r_r <= asrc_r[25:2];
            end
        end
    end

    // ---- CIC decimator 128 (N=4) ----
    wire signed [23:0] pcm_l_w, pcm_r_w;
    wire               pcm_l_stb, pcm_r_stb, pcm_stb;
    wire               k_stb_l = k_valid & ~k_ch;
    wire               k_stb_r = k_valid &  k_ch;
    cic128 #(.N(4), .R(128), .OS(16)) cic_l (
        .clk(clk25), .rst(rst), .k(k_out), .k_stb(k_stb_l),
        .pcm(pcm_l_w), .pcm_stb(pcm_l_stb)
    );
    cic128 #(.N(4), .R(128), .OS(16)) cic_r (
        .clk(clk25), .rst(rst), .k(k_out), .k_stb(k_stb_r),
        .pcm(pcm_r_w), .pcm_stb(pcm_r_stb)
    );
    assign pcm_stb = pcm_l_stb;

    // ---- AK4499EX MBD serializer (parallel to the I2S path) ----
    wire              mbd_bck_w, mbd_lrck_w, mbd_ready;
    wire signed [6:0] mbd_w;
    mbd_out #(.HALF(10), .LRCK_BCK(128), .PHASE(0)) mbd (       // rev B: BCK 5.6448 MHz
        .clk(clk25), .rst(rst), .k_valid(k_stb_l), .k_ch(k_ch), .k_code(k_out),
        .k_ready(mbd_ready), .bck(mbd_bck_w), .lrck(mbd_lrck_w), .mbd(mbd_w)
    );

    // ---- I2S transmitter ----
    reg signed [23:0] pcm_l, pcm_r;
    reg               pcm_load;
    always @(posedge clk25) begin
        if (rst) begin
            pcm_l <= 24'sd0; pcm_r <= 24'sd0; pcm_load <= 1'b0;
        end else begin
            pcm_load <= pcm_l_stb;
            if (pcm_l_stb) pcm_l <= pcm_l_w;
            if (pcm_r_stb) pcm_r <= pcm_r_w;
        end
    end

    wire bck, lrck, sdout;
    i2s_tx #(.DIV(40)) tx (
        .clk(clk25), .rst(rst), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_stb(pcm_load),
        .bck(bck), .lrck(lrck), .sdout(sdout)
    );

    // ---- AK4499EX control (SPI) ----
    wire pd_n, cs_n, sclk_c, mosi_w, spi_done;
    spi_init #(.HP(14)) spi (                          // rev B: CCLK 4.03 MHz
        .clk(clk25), .rst(rst),
        .pd_n(pd_n), .cs_n(cs_n), .sclk(sclk_c), .mosi(mosi_w), .done(spi_done)
    );

    // ---- necessary signals only: I2S to DAC + SPI + LOCK ----
    // TEMP TEST MAP: AK4499EX MBD on the first LA pod (DAC I2S still on J3.13-15)
    assign j3_out[0] = mbd_bck_w;  // J3.1 K2  MBD BCK 5.6448 MHz
    assign j3_out[1] = mbd_w[0];   // J3.2 K1  MBD1
    assign j3_out[2] = mbd_w[1];   // J3.3 L1  MBD2
    assign j3_out[3] = mbd_w[2];   // J3.4 L2  MBD3
    assign j3_out[4] = mbd_w[3];   // J3.5 K4  MBD4
    assign j3_out[5] = mbd_w[4];   // J3.6 J4  MBD5
    assign j3_out[6] = mbd_w[5];   // J3.7 G1  MBD6
    assign j3_out[7] = mbd_w[6];   // J3.8 G2  MBD7 (sign)

    // ---- J3.13..J3.40: AK4499EX interface + spares (j3_hi[0] = J3.13) ----
    assign j3_hi[0]    = bck;        // J3.13 C2  BCK
    assign j3_hi[1]    = lrck;       // J3.14 B2  LRCK (unused by 4499)
    assign j3_hi[2]    = sdout;      // J3.15 F1  DIN
    assign j3_hi[3]    = 1'b0;       // J3.16 free (MCLK comes from the DAC board)
    assign j3_hi[4]    = pd_n;       // J3.17 A1  PDN
    assign j3_hi[5]    = cs_n;       // J3.18 E1  CSN
    assign j3_hi[6]    = sclk_c;     // J3.19 D1  CCLK
    assign j3_hi[7]    = mosi_w;     // J3.20 E3  CDTI
    assign j3_hi[8]    = mbd_bck_w;  // J3.21 J2  MBD BCK (5.6448 MHz = 128*fs)
    assign j3_hi[9]    = mbd_w[0];   // J3.22 J1  MBD1 (LSB)
    assign j3_hi[10]   = mbd_w[1];   // J3.23 H4  MBD2
    assign j3_hi[11]   = mbd_w[2];   // J3.24 G4  MBD3
    assign j3_hi[12]   = mbd_w[3];   // J3.25 H2  MBD4
    assign j3_hi[13]   = mbd_w[4];   // J3.26 H1  MBD5
    assign j3_hi[14]   = mbd_w[5];   // J3.27 J7  MBD6
    assign j3_hi[15]   = mbd_w[6];   // J3.28 K7  MBD7 (sign)
    // ---- MUTEN pin FSM (rev F): hard mute only while the data is already zero ----
    // loss: stream_ok low -> fade-out -> zeros -> MUTEN low (>=100 us)
    // return: stream_ok stable -> MUTEN high at zero data -> ~0.2 ms -> fade-in
    localparam [2:0] M_MUTED = 3'd0, M_UNMUTE = 3'd1, M_FADEIN = 3'd2,
                     M_IDLE  = 3'd3, M_FADEOUT = 3'd4, M_FLUSH = 3'd5;
    // rev G: pipeline (interp x128 + SDM + MBD) needs ~1.5 ms to bring zeros to the pins
    localparam [15:0] FLUSH_TICKS    = 16'd128;  // 128/44.1k = 2.90 ms (>= 2x measured drain)
    localparam [15:0] MUTE_MIN_TICKS = 16'd8;    // 8/44.1k = 181 us (> 100 us, DS p.35)
    wire       gain_zero = (gain_r == 18'd0);
    wire       gain_nom  = (gain_r == GAIN_NOM);

    always @(posedge clk25) begin
        if (rst) begin
            mst <= M_MUTED; muten_r <= 1'b0; hold_cnt <= 16'd0;
        end else begin
            case (mst)
            M_MUTED: begin                       // rev G: count fs ticks, not clocks
                muten_r <= 1'b0;
                if (spi_done && stream_ok && hold_cnt >= MUTE_MIN_TICKS) begin
                    hold_cnt <= 16'd0;
                    mst      <= M_UNMUTE;
                end else if (fs_tick && hold_cnt != 16'hFFFF) begin
                    hold_cnt <= hold_cnt + 16'd1;
                end
            end
            M_UNMUTE: begin
                muten_r <= 1'b1;
                if (fs_tick) begin
                    if (hold_cnt >= 16'd8) begin
                        hold_cnt <= 16'd0;
                        mst      <= M_FADEIN;
                    end else begin
                        hold_cnt <= hold_cnt + 16'd1;
                    end
                end
            end
            M_FADEIN: begin
                muten_r <= 1'b1;
                if (!stream_ok)  mst <= M_FADEOUT;
                else if (gain_nom) mst <= M_IDLE;
            end
            M_IDLE: begin
                muten_r <= 1'b1;
                if (!stream_ok) mst <= M_FADEOUT;
            end
            M_FADEOUT: begin
                muten_r <= 1'b1;                 // stay open while the fade is running
                if (stream_ok) begin
                    mst <= M_FADEIN;
                end else if (gain_zero) begin
                    hold_cnt <= 16'd0;
                    mst      <= M_FLUSH;         // rev G: let the zeros reach the DAC first
                end
            end
            M_FLUSH: begin                       // gain=0, MUTEN still high, pipeline drains
                muten_r <= 1'b1;
                if (stream_ok) begin
                    mst <= M_FADEIN;             // no MUTEN toggle needed: data already zero
                end else if (fs_tick) begin
                    if (hold_cnt >= FLUSH_TICKS) begin
                        muten_r  <= 1'b0;        // hard mute now really at zero output
                        hold_cnt <= 16'd0;
                        mst      <= M_MUTED;
                    end else begin
                        hold_cnt <= hold_cnt + 16'd1;
                    end
                end
            end
            default: mst <= M_MUTED;
            endcase
        end
    end
    assign j3_hi[16]    = muten_r;   // J3.29 L8  MUTEN pin

    // ---- diagnostic: input data activity (DIN != 0), sticky over 2^16 clk ----
    reg  [15:0] din_cnt;
    reg         din_acc, din_act;
    always @(posedge clk25) begin
        if (rst) begin
            din_cnt <= 16'd0; din_acc <= 1'b0; din_act <= 1'b0;
        end else begin
            din_acc <= din_acc | i2s_din;
            if (din_cnt == 16'hFFFF) begin
                din_act <= din_acc | i2s_din;
                din_acc <= 1'b0;
                din_cnt <= 16'd0;
            end else din_cnt <= din_cnt + 16'd1;
        end
    end

    // ---- diagnostic: ASRC output data activity, sticky over 2^16 clk (0.58 ms) ----
    wire        nz  = (asrc_l[25:12] != 16'sd0) || (asrc_r[25:12] != 16'sd0);
    reg  [15:0] act_cnt;
    reg         act_acc, act;
    reg         sgn_d, ac_acc, ac_act;
    wire        sgn = asrc_l[25];
    always @(posedge clk25) begin
        if (rst) begin
            act_cnt <= 16'd0; act_acc <= 1'b0; act <= 1'b0;
            sgn_d <= 1'b0; ac_acc <= 1'b0; ac_act <= 1'b0;
        end else begin
            act_acc <= act_acc | nz;
            if (sgn != sgn_d) ac_acc <= 1'b1;
            sgn_d <= sgn;
            if (act_cnt == 16'hFFFF) begin
                act     <= act_acc | nz;
                ac_act  <= ac_acc | (sgn != sgn_d);
                act_acc <= 1'b0;
                ac_acc  <= 1'b0;
                act_cnt <= 16'd0;
            end else act_cnt <= act_cnt + 16'd1;
        end
    end
    // LA taps: input echo + status (8 channels on J3.33..J3.40)
    assign j3_hi[20]    = i2s_bck;        // J3.33 K9  BCK echo
    assign j3_hi[21]    = i2s_lrck;       // J3.34 L9  LRCK echo
    assign j3_hi[22]    = i2s_din;        // J3.35 K8  DIN echo
    assign j3_hi[23]    = stream_ok;      // J3.36 J8  ASRC open
    assign j3_hi[24]    = dbg_status[3];  // J3.37    1 = 2:1 decimator engaged
    assign j3_hi[25]    = dbg_status[13]; // J3.38    locked
    assign j3_hi[26]    = dbg_status[9];  // J3.39    fs_ok
    assign j3_hi[27]    = dbg_slow;       // J3.40    measured fs discriminator



endmodule

`default_nettype wire
