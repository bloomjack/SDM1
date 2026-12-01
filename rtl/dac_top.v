// ============================================================================
//  dac_top — 112.896 MHz build: asrc_feeder -> dt_chain (stereo) -> 2x cic32 -> pcm_mon -> i2s_tx
//                                    (PCM5102A monitor)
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
//
//  rev H (2026-11-20), fade topology:
//   * fade/MUTEN moved to fade_muten.v + fade_lut.v; the ramps are raised-cosine, so the
//     envelope's first sidelobe drops from ~-27 dB (linear) to ~-45 dB at the same length;
//   * asymmetric: fade-out 2 ms (must finish inside the ~2.5 ms of valid audio still in
//     the pipeline), fade-in 10 ms (nothing bounds it except time-to-sound);
//   * a stream loss now HOLDS the last valid sample pair instead of injecting zeros, so
//     the ramp acts on audio and the ending is a decay instead of a step.
// ============================================================================
`default_nettype none

module dac_top #(
    parameter integer MONITOR = 1       // 1 = bench: PCM5102A monitor (cic128 R=32 x2 +
                                       // pcm_mon + i2s_tx). 0 = release: MBD -> AK4499EX
                                       // only. Release top = dac_rel_top.v (dac.gprj);
                                       // bench project = dac_bench.gprj (top = dac_top).
                                       // MBD is FIXED dual-mono: bus A (L) on J4, bus B (R)
                                       // on J6, CSN_A J3.18, CSN_B J5.5. One DAC populated =
                                       // mono build (bus A); two = dual-mono.
    ,
    parameter integer AA = 0,          // 1 = anti-aliasing: two Lagrange windows + HB255 88.2->44.1
    parameter integer DBG_MBD = 0      // 1 = LA test: J3.33..40 carry MBD bus L (BCK + L1..L7)
) (
    input  wire       clk,
    input  wire       i2s_bck,     // I2S input from the transport (J3.30)
    input  wire       i2s_lrck,    //                              (J3.31)
    input  wire       i2s_din,     //                              (J3.32)
    output wire [7:0] j3_out,
    output wire [16:0] j3_hi,      // J3.13 .. J3.29 (SPI + MUTEN; J3.21-28 parked)
    output wire [7:0]  j3_dbg,     // J3.33 .. J3.40 (LA diagnostic taps)
    output wire [7:0]  mbd_l,      // J4.5..12: BCK_L + MBD_L1..7
    output wire [7:0]  mbd_r,      // J6.5..12: BCK_R + MBD_R1..7
    output wire        csn_r       // J5.5: CSN chip R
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

    // MBD mode is fixed: mono per chip, dual-mono buses (bus A=L, bus B=R).

    // ---- NCO removed: final path is external I2S -> ASRC ----

    reg  [11:0] tick;                   // fs = clk25/2560 = 44.1 kHz
    // rev H7f: register the tick pulse next to the counter. The combinational
    // (tick==0) compare drove the feeder's stream_ok CE through a long route
    // (tick_9 -> af/stream_ok/CE = 8.10 ns in the H7e build).
    wire        fs_tick_now = (tick == 12'd0);
    reg         fs_tick;
    always @(posedge clk25) fs_tick <= fs_tick_now;
    reg         pend_l, pend_r;
    reg  signed [23:0] asrc_l_r, asrc_r_r;      // ASRC outputs latched at fs_tick
    wire signed [25:0] asrc_l, asrc_r;
    wire               asrc_valid;
    wire        [15:0] dbg_status;
    wire               dbg_slow;
    wire               dt_ovf, mbd_ovf, sdm_sat;   // datapath faults
    wire               mon_err;                   // monitor queue overflow (STICKY in pcm_mon)
    reg                mon_err_q = 1'b0;
    // rev H7b (verifier): pcm_mon.err is sticky (cleared only by reset). fault_agg.warn is an
    // EVENT input with WARN_HOLD: a level would pin level=1 forever after the first overflow
    // and hide every later core_udf/core_late/rx_ovf/slot_err warning. Feed the rising edge.
    always @(posedge clk25) mon_err_q <= mon_err;
    wire               mon_err_ev = mon_err & ~mon_err_q;
    wire               fault_kill;
    wire [1:0]         fault_level;
    wire [7:0]         fault_src;

    wire               pcm_ready;
    wire signed [7:0]  k_out;
    wire               k_valid, k_ch;

    // ---- digital fade + MUTEN (rev H) --------------------------------------
    // Raised-cosine ramps, hold-last-frame topology: fade-out 2 ms (bounded by the
    // ~2.5 ms of valid audio still inside the pipeline), fade-in 10 ms. The DAC is
    // hard-muted only after gain=0 and the zeros have reached the pins (fade_muten).
    wire        stream_ok;                 // from asrc_feeder
    wire        spi_done;                  // from spi_init
    wire [17:0] gain_r;
    wire        muten_r;
    wire [2:0]  fade_state;                // reserved for a debug tap

    fade_muten fade (
        .clk(clk25), .rst(rst), .tick(fs_tick),
        .stream_ok(stream_ok), .spi_done(spi_done),
        .gain(gain_r), .muten(muten_r), .state(fade_state), .kill(fault_kill)
    );

    wire               feed_ch    = ~pend_l;                    // L first, then R
    wire               feed_valid = (pend_l | pend_r) & pcm_ready;
    // rev H: on loss the last VALID sample pair is held (sample-and-hold) instead of
    // feeding zeros. The stream stays continuous, so the raised-cosine ramp is what
    // brings the output to zero; feeding zeros made the ramp multiply silence and the
    // audio stopped with a step at the dt_chain input.
    wire signed [23:0] feed_pcm   = feed_ch ? asrc_r_r : asrc_l_r;

    asrc_feeder #(.AA(AA)) af(.clk(clk25), .rst(rst), .tick(fs_tick),
        .bck_i(i2s_bck), .lrck_i(i2s_lrck), .din_i(i2s_din),
        .out_l(asrc_l), .out_r(asrc_r), .out_valid(asrc_valid), .stream_ok(stream_ok),
        .dbg_locked(), .dbg_timeout(), .dbg_frame(), .dbg_slow(dbg_slow), .dbg_status(dbg_status));

    // ---- fault policy: one place decides what a fault means -----------------
    // critical (data already damaged) -> kill: mute now, no fade
    // warning (legal during re-acquire) -> level only, audio keeps playing
    fault_agg fagg (.clk(clk25), .rst(rst), .tick(fs_tick),
        .run(dbg_status[14]),
        .core_udf(dbg_status[8]), .core_ovf(dbg_status[7]), .core_late(dbg_status[6]),
        .rx_ovf(dbg_status[5]), .slot_err(dbg_status[4]),
        .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat), .mon_err(mon_err_ev),
        .kill(fault_kill), .level(fault_level), .src(fault_src));

    dt_chain #(.MS(10)) chain (
        .clk(clk25), .rst(rst),
        .pcm_valid(feed_valid), .pcm_ch(feed_ch), .pcm(feed_pcm), .gain(gain_r),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(), .dbg_ich(), .dbg_xint(), .dbg_v0(), .dbg_v1(),
        .ovf(dt_ovf), .sdm_sat(sdm_sat)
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
            if (fs_tick && stream_ok) begin         // rev H: hold the last VALID pair
                asrc_l_r <= asrc_l[25:2];          // Q1.25 -> Q1.23
                asrc_r_r <= asrc_r[25:2];
            end
        end
    end

    // ---- k-stream channel strobes (shared: MBD serializer and the optional monitor) ----
    wire               k_stb_l = k_valid & ~k_ch;
    wire               k_stb_r = k_valid &  k_ch;

    // ---- PCM5102A monitor path: CIC(4,32) -> HB63 -> HB191 -> 44.1 kHz (MONITOR=1) ----
    // CIC(4,128) drooped -12.7 dB at 20 kHz. CIC32 alone droops only -0.74 dB there,
    // and two flat decimating halfbands (63 and 191 taps, Q1.27) take 176.4 kHz down
    // to 44.1 kHz on the single multiplier freed by the fade fold (pcm_mon.v).
    // MONITOR=0 (dac_rel_top.v): the whole branch is pruned by the synthesizer, J3.13..15
    // stay low and the chip resources go to the MBD-only release path.
    wire bck, lrck, sdout;
    generate if (MONITOR) begin : g_mon
        wire signed [23:0] cic_l_w, cic_r_w;
        wire               cic_l_stb, cic_r_stb;
        cic128 #(.N(4), .R(32), .OS(16)) cic_l (
            .clk(clk25), .rst(rst), .k(k_out), .k_stb(k_stb_l),
            .pcm(cic_l_w), .pcm_stb(cic_l_stb)
        );
        cic128 #(.N(4), .R(32), .OS(16)) cic_r (
            .clk(clk25), .rst(rst), .k(k_out), .k_stb(k_stb_r),
            .pcm(cic_r_w), .pcm_stb(cic_r_stb)
        );

        wire signed [23:0] mon_l, mon_r;
        wire               mon_valid;
        pcm_mon mon (
            .clk(clk25), .rst(rst),
            .in_valid(cic_l_stb | cic_r_stb), .in_ch(cic_r_stb),
            .in_data(cic_r_stb ? cic_r_w : cic_l_w),
            .out_valid(mon_valid), .out_l(mon_l), .out_r(mon_r), .err(mon_err)
        );

        // ---- I2S transmitter ----
        // pcm_mon already presents both channels on one strobe (a tick's L and R can be
        // several hundred clocks apart when a MAC job is queued), so no latch is needed.
        i2s_tx #(.DIV(40)) tx (
            .clk(clk25), .rst(rst), .pcm_l(mon_l), .pcm_r(mon_r), .pcm_stb(mon_valid),
            .bck(bck), .lrck(lrck), .sdout(sdout)
        );
    end else begin : g_nomon
        assign bck    = 1'b0;      // J3.13 BCK  - unused in the release build
        assign lrck   = 1'b0;      // J3.14 LRCK
        assign sdout  = 1'b0;      // J3.15 DIN
        assign mon_err = 1'b0;     // no monitor queue -> cannot overflow
    end endgenerate

    // ---- AK4499EX MBD serializer (fixed dual-mono) ----
    wire              mbd_bck_w, mbd_bck_b_w, mbd_lrck_w, mbd_ready;
    wire signed [6:0] mbd_w, mbd_b_w;
    mbd_out #(.HALF(10), .LRCK_BCK(128), .PHASE(0)) mbd (       // BCK 5.6448 MHz
        .clk(clk25), .rst(rst),
        .k_valid(k_valid), .k_ch(k_ch), .k_code(k_out),
        .k_ready(mbd_ready), .bck(mbd_bck_w), .bck_b(mbd_bck_b_w), .lrck(mbd_lrck_w),
        .mbd(mbd_w), .mbd_b(mbd_b_w), .ovf(mbd_ovf)
    );

    // ---- AK4499EX control (SPI): fixed two chips, MONO bytes ----
    wire pd_n, cs_n, cs_n_b_w, sclk_c, mosi_w;
    spi_init #(.HP(14)) spi (                          // CCLK 4.03 MHz
        .clk(clk25), .rst(rst),
        .pd_n(pd_n), .cs_n(cs_n), .cs_n_b(cs_n_b_w),
        .sclk(sclk_c), .mosi(mosi_w), .done(spi_done)
    );

    // ---- necessary signals only: I2S to DAC + SPI + LOCK ----
    // TEMP TEST MAP: AK4499EX MBD on the first LA pod (DAC I2S still on J3.13-15)
    // rev H2: the first LA pod (J3.1-8) carries the RAW transport input instead of the MBD
    // duplicates - MBD was verified bit-exact (T9) and is still on J3.21-28 for the DAC.
    // Tapped before the receiver's synchroniser, so the LA sees the true Reflex waveform.
    assign j3_out[0] = i2s_bck;    // J3.1 K2  transport BCK
    assign j3_out[1] = i2s_lrck;   // J3.2 K1  transport LRCK
    assign j3_out[2] = i2s_din;    // J3.3 L1  transport DIN
    assign j3_out[3] = 1'b0;       // J3.4 L2
    assign j3_out[4] = 1'b0;       // J3.5 K4
    assign j3_out[5] = 1'b0;       // J3.6 J4
    assign j3_out[6] = 1'b0;       // J3.7 G1
    assign j3_out[7] = 1'b0;       // J3.8 G2

    // ---- J3.13..J3.29: AK4499EX interface + MUTEN (j3_hi[0] = J3.13) ----
    assign j3_hi[0]    = bck;        // J3.13 C2  BCK
    assign j3_hi[1]    = lrck;       // J3.14 B2  LRCK (unused by 4499)
    assign j3_hi[2]    = sdout;      // J3.15 F1  DIN
    assign j3_hi[3]    = 1'b0;       // J3.16 free (MCLK comes from the DAC board)
    assign j3_hi[4]    = pd_n;       // J3.17 A1  PDN
    assign j3_hi[5]    = cs_n;       // J3.18 E1  CSN
    assign j3_hi[6]    = sclk_c;     // J3.19 D1  CCLK
    assign j3_hi[7]    = mosi_w;     // J3.20 E3  CDTI
    // J3.21-28 (old single-chip MBD bus) are parked at 0: the MBD goes to J4/J6.
    assign j3_hi[8]    = 1'b0;      // J3.21 J2
    assign j3_hi[9]    = 1'b0;      // J3.22 J1
    assign j3_hi[10]   = 1'b0;      // J3.23 H4
    assign j3_hi[11]   = 1'b0;      // J3.24 G4
    assign j3_hi[12]   = 1'b0;      // J3.25 H2
    assign j3_hi[13]   = 1'b0;      // J3.26 H1
    assign j3_hi[14]   = 1'b0;      // J3.27 J7
    assign j3_hi[15]   = 1'b0;      // J3.28 K7
    // ---- MUTEN pin: owned by fade_muten (fade -> flush -> mute at zero output) ----
    assign j3_hi[16]    = muten_r;   // J3.29 L8  MUTEN pin

    // ---- LA taps on J3.33..40; DBG_MBD=1 replaces the status flags with MBD bus L ----
    generate if (DBG_MBD) begin : g_dbgmbd
        assign j3_dbg[0] = mbd_bck_w;      // J3.33 K9  MBD BCK_L 5.6448 MHz
        assign j3_dbg[1] = mbd_w[0];       // J3.34 L9  L1 (LSB)
        assign j3_dbg[2] = mbd_w[1];       // J3.35 K8
        assign j3_dbg[3] = mbd_w[2];       // J3.36 J8
        assign j3_dbg[4] = mbd_w[3];       // J3.37 F6
        assign j3_dbg[5] = mbd_w[4];       // J3.38 F7
        assign j3_dbg[6] = mbd_w[5];       // J3.39 J10
        assign j3_dbg[7] = mbd_w[6];       // J3.40 J11 L7
    end else begin : g_dbgst
        assign j3_dbg[0]    = stream_ok;      // J3.33 K9  ASRC open
        assign j3_dbg[1]    = dbg_status[13]; // J3.34 L9  locked
        assign j3_dbg[2]    = dbg_status[9];  // J3.35 K8  fs_ok
        assign j3_dbg[3]    = dbg_status[8];  // J3.36 J8  udf (sticky)
        assign j3_dbg[4]    = dbg_status[7];  // J3.37 F6  ovf (sticky)
        assign j3_dbg[5]    = dbg_status[6];  // J3.38 F7  late (sticky)
        assign j3_dbg[6]    = dbg_status[5];  // J3.39 J10 rx_ovf (sticky)
        assign j3_dbg[7]    = dbg_status[4];  // J3.40 J11 slot_err (sticky)
    end endgenerate

    // ---- fixed dual-mono: bus A (L) on J4.5..12, bus B (R) on J6.5..12 -----------
    // J4.5  C11_IOL5A  BCK_L      J4.6  C10_IOL5B  L1 (LSB)   ... J4.12 G10_IOT7B  L7
    // J6.5  H5_IOT61A  BCK_R      J6.6  J5_IOT61B  R1 (LSB)   ... J6.12 G5_IOT72B  R7
    assign mbd_l[0] = mbd_bck_w;
    assign mbd_l[1] = mbd_w[0];
    assign mbd_l[2] = mbd_w[1];
    assign mbd_l[3] = mbd_w[2];
    assign mbd_l[4] = mbd_w[3];
    assign mbd_l[5] = mbd_w[4];
    assign mbd_l[6] = mbd_w[5];
    assign mbd_l[7] = mbd_w[6];
    assign mbd_r[0] = mbd_bck_b_w;
    assign mbd_r[1] = mbd_b_w[0];
    assign mbd_r[2] = mbd_b_w[1];
    assign mbd_r[3] = mbd_b_w[2];
    assign mbd_r[4] = mbd_b_w[3];
    assign mbd_r[5] = mbd_b_w[4];
    assign mbd_r[6] = mbd_b_w[5];
    assign mbd_r[7] = mbd_b_w[6];
    assign csn_r    = cs_n_b_w;                        // J5.5 L5: CSN chip R



endmodule

`default_nettype wire
