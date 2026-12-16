// ============================================================================
//  dac_top ??? 112.896 MHz build: asrc_feeder -> dt_chain (stereo) -> mbd_out (AK4499EX)
//                               + spi_init; fixed dual-mono (bus A on J4, bus B on J6).
//  rev T33 (2026-12-01): the analog monitor branch was removed; the release is MBD-only.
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
    // MBD is FIXED dual-mono: bus A (L) on J4, bus B (R) on J6, CSN_A J3.18, CSN_B J5.5.
    // One DAC populated = mono build (bus A); two = dual-mono. Release top = dac_rel_top.v.
    parameter integer AA = 0,          // 1 = anti-aliasing: two Lagrange windows + HB255 88.2->44.1
    parameter integer DBG_MBD = 0,     // 1 = LA test: J3.33..40 carry MBD bus L (BCK + L1..L7)
    parameter integer I2S_DEGLITCH = 0 // 1 = 3-clk deglitcher on the I2S inputs (debug)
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
    wire               dbg_iv, dbg_ich, dbg_v0, dbg_v1;   // dt_chain taps (DBG_MBD=6)
    wire signed [28:0] dbg_xint;
    wire signed [25:0] dbg_idata;
    wire               dbg_empty, dbg_afull;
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
        .gain(gain_r), .unmute(muten_r), .state(fade_state), .kill(fault_kill)
    );

    wire               feed_ch    = ~pend_l;                    // L first, then R
    wire               feed_valid = (pend_l | pend_r) & pcm_ready;
    // rev H: on loss the last VALID sample pair is held (sample-and-hold) instead of
    // feeding zeros. The stream stays continuous, so the raised-cosine ramp is what
    // brings the output to zero; feeding zeros made the ramp multiply silence and the
    // audio stopped with a step at the dt_chain input.
    wire signed [23:0] feed_pcm   = feed_ch ? asrc_r_r : asrc_l_r;

    asrc_feeder #(.AA(AA), .I2S_DEGLITCH(I2S_DEGLITCH)) af(.clk(clk25), .rst(rst), .tick(fs_tick),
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
        .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat),
        .kill(fault_kill), .level(fault_level), .src(fault_src));

    dt_chain #(.MS_DIV(10)) chain (
        .clk(clk25), .rst(rst),
        .pcm_valid(feed_valid), .pcm_ch(feed_ch), .pcm(feed_pcm), .gain(gain_r),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(dbg_iv), .dbg_ich(dbg_ich), .dbg_xint(dbg_xint), .dbg_v0(dbg_v0), .dbg_v1(dbg_v1),
        .dbg_idata(dbg_idata), .dbg_empty(dbg_empty), .dbg_afull(dbg_afull),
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
        .cclk(sclk_c), .cdti(mosi_w), .done(spi_done)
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
    // ---- J3.6..8: unused (0) and in the first LA pod -> DBG_MBD=11 status port.
    // 40 bits per fs tick, MSB first, sync bit = 1:
    //   sync(1) | dbg_status[15:0] | fault_src[7:0] | kill | stream_ok | spi_done |
    //   muten | gain==NOM | gain==0 | fade_state[2:0] | xq[25] | latch[23] |
    //   kill_seen | gnom_seen | ok_seen | xq_seen
    // SCLK = clk25/64 (1.764 MHz, 14 samples/bit at the LA's 25 MHz).
    generate if (DBG_MBD == 11 || DBG_MBD == 12 || DBG_MBD == 13) begin : g_dbgstat
        reg  [5:0]  scnt, bidx;
        reg  [39:0] sr;
        reg         kill_seen, gnom_seen, ok_seen, xq_seen;
        wire [38:0] frame = {dbg_status, fault_src, fault_kill, stream_ok, spi_done,
                             muten_r, (gain_r == 18'd105513), (gain_r == 18'd0),
                             fade_state, dbg_xint[25], asrc_l_r[23],
                             kill_seen, gnom_seen, ok_seen, (|dbg_xint[25:18])};
        always @(posedge clk25) begin
            if (rst) begin
                scnt <= 6'd0; bidx <= 6'd0; sr <= 40'd0;
                kill_seen <= 1'b0; gnom_seen <= 1'b0; ok_seen <= 1'b0; xq_seen <= 1'b0;
            end else begin
                if (fault_kill)               kill_seen <= 1'b1;
                if (gain_r == 18'd105513)     gnom_seen <= 1'b1;
                if (stream_ok)                ok_seen   <= 1'b1;
                if (|dbg_xint[25:18])         xq_seen   <= 1'b1;
                scnt <= (scnt == 6'd63) ? 6'd0 : scnt + 6'd1;
                if (scnt == 6'd0) begin                  // new bit on the SCLK falling edge
                    if (bidx == 6'd0) sr <= {1'b1, frame};
                    else              sr <= {sr[38:0], 1'b0};
                    bidx <= (bidx == 6'd39) ? 6'd0 : bidx + 6'd1;
                end
            end
        end
        assign j3_out[5] = sr[39];             // J3.6 J4  DATA (MSB first)
        assign j3_out[6] = scnt[5];            // J3.7 G1  SCLK
        assign j3_out[7] = (bidx == 6'd1);     // J3.8 G2  FRAME (high with the sync bit)
    end else begin : g_nostat
        assign j3_out[5] = 1'b0;               // J3.6 J4
        assign j3_out[6] = 1'b0;               // J3.7 G1
        assign j3_out[7] = 1'b0;               // J3.8 G2
    end endgenerate

    // ---- J3.13..J3.29: AK4499EX control + MUTEN (j3_hi[0] = J3.13) ----
    // ---- J3.13..15: free after the PCM5102A monitor removal ----
    assign j3_hi[0]    = 1'b0;       // J3.13 C2  free
    assign j3_hi[1]    = 1'b0;       // J3.14 B2  free
    assign j3_hi[2]    = 1'b0;       // J3.15 F1  free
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
    generate if (DBG_MBD == 10 || DBG_MBD == 11) begin : g_dbgmbdxq
        // full serialized code + xq magnitude bit (DBG_MBD=10; 11 = same taps + status port)
        assign j3_dbg[0] = mbd_w[0];                      // J3.33 -> D14 (L1)
        assign j3_dbg[1] = mbd_w[1];                      // J3.34 -> D12
        assign j3_dbg[2] = mbd_w[2];                      // J3.35 -> D13
        assign j3_dbg[3] = mbd_w[3];                      // J3.36 -> D15
        assign j3_dbg[4] = mbd_w[4];                      // J3.37 -> D8
        assign j3_dbg[5] = mbd_w[5];                      // J3.38 -> D10
        assign j3_dbg[6] = mbd_w[6];                      // J3.39 -> D9
        assign j3_dbg[7] = dbg_xint[25];                  // J3.40 -> D11 xq>=0.5*2^26?
    end else if (DBG_MBD == 9) begin : g_dbgxqmbd
        // xq and the serialized code at the same time (DBG_MBD=9)
        assign j3_dbg[0] = dbg_xint[25];                  // J3.33 -> D14
        assign j3_dbg[1] = dbg_xint[24];                  // J3.34 -> D12
        assign j3_dbg[2] = dbg_xint[23];                  // J3.35 -> D13
        assign j3_dbg[3] = mbd_w[6];                      // J3.36 -> D15
        assign j3_dbg[4] = mbd_w[5];                      // J3.37 -> D8
        assign j3_dbg[5] = mbd_w[4];                      // J3.38 -> D10
        assign j3_dbg[6] = mbd_w[3];                      // J3.39 -> D9
        assign j3_dbg[7] = (fade_state == 3'd3);          // J3.40 -> D11
    end else if (DBG_MBD == 8) begin : g_dbgmix
        // combined probe (DBG_MBD=8): latch vs SDM input vs fade
        assign j3_dbg[0] = asrc_l_r[21];                  // J3.33 -> D14
        assign j3_dbg[1] = asrc_l_r[20];                  // J3.34 -> D12
        assign j3_dbg[2] = dbg_xint[25];                  // J3.35 -> D13
        assign j3_dbg[3] = dbg_xint[24];                  // J3.36 -> D15
        assign j3_dbg[4] = dbg_xint[23];                  // J3.37 -> D8
        assign j3_dbg[5] = (fade_state == 3'd3);          // J3.38 -> D10  M_IDLE
        assign j3_dbg[6] = gain_r[16];                    // J3.39 -> D9
        assign j3_dbg[7] = stream_ok;                     // J3.40 -> D11
    end else if (DBG_MBD == 7) begin : g_dbgidata
        // interp output / FIFO state probe (DBG_MBD=7)
        assign j3_dbg[0] = dbg_idata[25];                 // J3.33 -> D14
        assign j3_dbg[1] = dbg_idata[24];                 // J3.34 -> D12
        assign j3_dbg[2] = dbg_idata[23];                 // J3.35 -> D13
        assign j3_dbg[3] = dbg_idata[22];                 // J3.36 -> D15
        assign j3_dbg[4] = dbg_iv;                        // J3.37 -> D8
        assign j3_dbg[5] = dbg_empty;                     // J3.38 -> D10
        assign j3_dbg[6] = dbg_afull;                     // J3.39 -> D9
        assign j3_dbg[7] = dbg_ich;                       // J3.40 -> D11
    end else if (DBG_MBD == 6) begin : g_dbgxq
        // dt_chain internal probe (DBG_MBD=6): SDM input xq top bits + handshake
        assign j3_dbg[0] = dbg_xint[25];                  // J3.33 -> D14
        assign j3_dbg[1] = dbg_xint[24];                  // J3.34 -> D12
        assign j3_dbg[2] = dbg_xint[23];                  // J3.35 -> D13
        assign j3_dbg[3] = dbg_iv;                        // J3.36 -> D15 interp out_valid
        assign j3_dbg[4] = dbg_ich;                       // J3.37 -> D8
        assign j3_dbg[5] = dbg_v0;                        // J3.38 -> D10
        assign j3_dbg[6] = dbg_v1;                        // J3.39 -> D9
        assign j3_dbg[7] = pcm_ready;                     // J3.40 -> D11
    end else if (DBG_MBD == 5) begin : g_dbglatch
        // latch/dt_chain input probe (DBG_MBD=5)
        assign j3_dbg[0] = asrc_l_r[23];                  // J3.33 -> D14 latch bit 23
        assign j3_dbg[1] = asrc_l_r[22];                  // J3.34 -> D12
        assign j3_dbg[2] = asrc_l_r[21];                  // J3.35 -> D13
        assign j3_dbg[3] = asrc_l_r[20];                  // J3.36 -> D15
        assign j3_dbg[4] = asrc_l[23];                    // J3.37 -> D8  ASRC output (ref)
        assign j3_dbg[5] = feed_valid;                    // J3.38 -> D10
        assign j3_dbg[6] = pcm_ready;                     // J3.39 -> D9
        assign j3_dbg[7] = stream_ok;                     // J3.40 -> D11
    end else if (DBG_MBD == 4) begin : g_dbgfade
        // fade/gain probe (DBG_MBD=4): state 0=MUTED 1=UNMUTE 2=FADEIN 3=IDLE 4=FADEOUT 5=FLUSH
        assign j3_dbg[0] = fade_state[0];                 // J3.33 -> D14
        assign j3_dbg[1] = fade_state[1];                 // J3.34 -> D12
        assign j3_dbg[2] = fade_state[2];                 // J3.35 -> D13
        assign j3_dbg[3] = muten_r;                       // J3.36 -> D15
        assign j3_dbg[4] = gain_r[17];                    // J3.37 -> D8
        assign j3_dbg[5] = gain_r[16];                    // J3.38 -> D10
        assign j3_dbg[6] = gain_r[15];                    // J3.39 -> D9
        assign j3_dbg[7] = asrc_l[23];                    // J3.40 -> D11 (input is flowing)
    end else if (DBG_MBD == 3) begin : g_dbgasrc
        // ASRC output probe (DBG_MBD=3): bits 25..22 of asrc_l (Q1.25) + handshake flags
        assign j3_dbg[0] = asrc_l[25];                    // J3.33 -> D14
        assign j3_dbg[1] = asrc_l[24];                    // J3.34 -> D12
        assign j3_dbg[2] = asrc_l[23];                    // J3.35 -> D13
        assign j3_dbg[3] = asrc_l[22];                    // J3.36 -> D15
        assign j3_dbg[4] = asrc_valid;                    // J3.37 -> D8  feeder out_valid
        assign j3_dbg[5] = stream_ok;                     // J3.38 -> D10
        assign j3_dbg[6] = pcm_ready;                     // J3.39 -> D9  dt_chain in_ready
        assign j3_dbg[7] = pend_l;                        // J3.40 -> D11 feed pending L
    end else if (DBG_MBD == 2) begin : g_dbgflt
        // bench diagnosis of the mute/gain path (DBG_MBD=2); pin map as the status build
        assign j3_dbg[0] = stream_ok;                     // J3.33 -> D14
        assign j3_dbg[1] = spi_done;                      // J3.34 -> D12
        assign j3_dbg[2] = muten_r;                       // J3.35 -> D13
        assign j3_dbg[3] = fault_kill;                    // J3.36 -> D15
        assign j3_dbg[4] = dt_ovf;                        // J3.37 -> D8
        assign j3_dbg[5] = mbd_ovf;                       // J3.38 -> D10
        assign j3_dbg[6] = sdm_sat;                       // J3.39 -> D9
        assign j3_dbg[7] = (gain_r == 18'd105513);        // J3.40 -> D11 gain == GAIN_NOM
    end else if (DBG_MBD == 12) begin : g_dbgquiet
        // DBG_MBD=12: status port on J3.6..8, but the J3.33..40 taps are kept STATIC
        // (8'b0) so the 5.6 MHz MBD bus cannot couple into the I2S inputs.
        assign j3_dbg = 8'd0;
    end else if (DBG_MBD) begin : g_dbgmbd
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
