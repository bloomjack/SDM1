// ============================================================================
//  dac_direct_top — release path WITHOUT the ASRC (2026-12-16, final decision).
//
//  External I2S -> i2s_direct (rx + fs-ratio detector + HB255 decimator) -> pcm_sdm_chain
//  (gain 0.805, interp x128, 2x SDM 7-bit) -> mbd_out (fixed dual-mono) -> AK4499EX.
//  PLLA: MCLK (22.5792 or 24.576 MHz) x 40 / 8 = 112.896 / 122.88 MHz; the fs tick,
//  pcm_sdm_chain MS grid and mbd_out BCK/LRCK all scale with clk_sys, so one bitstream
//  serves both families:
//     44.1 / 88.2 / 176.4 kHz : MCLK 22.5792, clk_sys 112.896 -> fs_out 44.1 kHz
//     48   / 96   / 192   kHz : MCLK 24.576, clk_sys 122.88  -> fs_out 48   kHz
//  The source must belong to the family of the MCLK supplied by the board.
//
//  MCLK/BCK ratio is fixed 4 (MCLK 512fs, BCK 128fs, OSR128).  SPI: fixed dual-mono,
//  MSTBN=1 (no auto standby on MCLK stop), OSR128, STME=0, VTSEL=0, MUTEN.
// ============================================================================
`default_nettype none

module dac_direct_top (
    input  wire       clk,
    input  wire       i2s_bck,     // I2S input from the transport (J3.30)
    input  wire       i2s_lrck,    //                              (J3.31)
    input  wire       i2s_din,     //                              (J3.32)
    input  wire [3:0] sw_bcd,      // PT65-501L254 BCD switch: J3.4..7 (weights 1,2,4,8), common GND
    output wire [2:0] j3_out,
    output wire [16:0] j3_hi,      // J3.13 .. J3.29 (SPI + MUTEN; J3.21-28 parked)
    output wire [7:0]  j3_dbg,     // J3.33 .. J3.40 (LA diagnostic taps)
    output wire [7:0]  mbd_l,      // J4.5..12: BCK_L + MBD_L1..7
    output wire [7:0]  mbd_r,      // J6.5..12: BCK_R + MBD_R1..7
    output wire        csn_r       // J5.5: CSN chip R
);
    wire gw_gnd = 1'b0;
    wire clk_sys, pll_lock;

    PLLA pll_i (
        .LOCK(pll_lock), .CLKOUT0(clk_sys),
        .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(), .MDRDO(),
        .CLKIN(clk), .CLKFB(gw_gnd), .RESET(gw_gnd), .PLLPWD(gw_gnd), .RESET_I(gw_gnd), .RESET_O(gw_gnd),
        .PSSEL({3{gw_gnd}}), .PSDIR(gw_gnd), .PSPULSE(gw_gnd), .SSCPOL(gw_gnd), .SSCON(gw_gnd),
        .SSCMDSEL({6{gw_gnd}}), .SSCMDSEL_FRAC({3{gw_gnd}}),
        .MDCLK(gw_gnd), .MDOPC({2{gw_gnd}}), .MDAINC(gw_gnd), .MDWDI({8{gw_gnd}})
    );
    // FCLKIN is the tool's reference frequency only (the hardware multiplier is 40/8 = x5):
    // worst case 24.576 MHz -> 122.88 MHz is used so the STA model matches the 48-family
    // constraint; the 44.1 family (22.5792) runs the same bitstream at 112.896 MHz.
    defparam pll_i.FCLKIN = "24.576";
    defparam pll_i.CLKFB_SEL = "INTERNAL";
    defparam pll_i.MDIV_SEL = 40;       // VCO 903.168 MHz (22.5792) / 983.04 MHz (24.576)
    defparam pll_i.ODIV0_SEL = 8;       // 112.896 MHz / 122.88 MHz
    defparam pll_i.CLKOUT0_EN = "TRUE";

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk_sys) lock_s <= {lock_s[0], pll_lock};

    // ---- fs tick: 2560 clk_sys = one fs_out period (44.1k @112.896 / 48k @122.88) ----
    reg  [11:0] tick;
    wire        fs_tick_now = (tick == 12'd0);
    reg         fs_tick;
    always @(posedge clk_sys) begin
        if (rst) begin tick <= 12'd0; fs_tick <= 1'b0; end
        else begin
            tick    <= (tick == 12'd2559) ? 12'd0 : tick + 12'd1;
            fs_tick <= fs_tick_now;
        end
    end

    // ---- I2S input stage: rx + fs-ratio detector + HB255 decimator ----------------
    wire signed [25:0] in_data;     // Q1.25
    wire               in_valid, in_ch, stream_ok, fs_ok, in_tmo, slot_err;
    wire        [1:0]  dsel;        // 0 invalid, 1 = x1, 2 = x2, 3 = x4
    i2s_direct #(.DEGLITCH(0)) din (
        .clk(clk_sys), .rst(rst),
        .bck_i(i2s_bck), .lrck_i(i2s_lrck), .din_i(i2s_din),
        .out_data(in_data), .out_valid(in_valid), .out_ch(in_ch),
        .stream_ok(stream_ok), .dsel(dsel),
        .fs_ok(fs_ok), .timeout(in_tmo), .slot_err_o(slot_err)
    );

    // ---- filter mode selector: PT65-501L254 BCD (J3.4..7), debounced in clk_sys ----
    wire [3:0] filter_mode;
    wire       filter_chg;
    filter_sel #(.DEB(21'd1130000)) fsel (
        .clk(clk_sys), .rst(rst), .sw_bcd(sw_bcd),
        .mode(filter_mode), .mode_chg(filter_chg)
    );

    // ---- held pair: updated only while the stream is valid; on loss the last samples
    // stay (sample-and-hold) and the fade ramp acts on audio, not on zeros
    reg signed [23:0] lat_l, lat_r;
    always @(posedge clk_sys) begin
        if (rst) begin lat_l <= 24'sd0; lat_r <= 24'sd0; end
        else if (stream_ok && in_valid) begin
            if (in_ch) lat_r <= in_data[25:2];   // Q1.25 -> Q1.23
            else       lat_l <= in_data[25:2];
        end
    end

    reg  pend_l, pend_r;
    wire pcm_ready;
    wire feed_ch    = ~pend_l;                    // L first, then R
    wire feed_valid = (pend_l | pend_r) & pcm_ready;
    wire signed [23:0] feed_pcm = feed_ch ? lat_r : lat_l;
    always @(posedge clk_sys) begin
        if (rst) begin pend_l <= 1'b0; pend_r <= 1'b0; end
        else begin
            pend_l <= fs_tick | (pend_l & ~(feed_valid & ~feed_ch));
            pend_r <= fs_tick | (pend_r & ~(feed_valid &  feed_ch));
        end
    end

    // ---- fade + MUTEN (held by fade_muten) -----------------------------------------
    wire        spi_done;
    wire [17:0] gain_q;
    wire        muten_q;
    wire [2:0]  fade_state;
    wire        fault_kill;
    wire [1:0]  fault_level;
    wire [7:0]  fault_src;
    wire        dt_ovf, mbd_ovf, sdm_sat;
    wire signed [7:0] k_out;
    wire        k_valid, k_ch;

    fade_muten fade (
        .clk(clk_sys), .rst(rst), .tick(fs_tick),
        .stream_ok(stream_ok), .spi_done(spi_done),
        .gain(gain_q), .unmute(muten_q), .state(fade_state), .kill(fault_kill)
    );

    fault_agg fagg (.clk(clk_sys), .rst(rst), .tick(fs_tick),
        .run(stream_ok),
        .core_udf(1'b0), .core_ovf(1'b0), .core_late(1'b0), .rx_ovf(1'b0), .slot_err(slot_err),
        .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat),
        .kill(fault_kill), .level(fault_level), .src(fault_src));

    // ---- pcm_sdm_chain: gain 0.805 -> interp x128 -> 2x SDM ----------------------------
    pcm_sdm_chain #(.MS_DIV(10)) chain (
        .clk(clk_sys), .rst(rst),
        .pcm_valid(feed_valid), .pcm_ch(feed_ch), .pcm(feed_pcm), .gain(gain_q),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(), .dbg_ich(), .dbg_xint(), .dbg_v0(), .dbg_v1(),
        .dbg_idata(), .dbg_empty(), .dbg_afull(),
        .ovf(dt_ovf), .sdm_sat(sdm_sat)
    );

    // ---- AK4499EX MBD serializer (fixed dual-mono) --------------------------------
    wire              mbd_bck_w, bck_r_w, mbd_lrck_w, mbd_ready, mbd_tog;
    wire signed [6:0] mbd_w, mbd_b_w;
    mbd_out #(.HALF(10), .LRCK_BCK(128), .PHASE(0)) mbd (
        .clk(clk_sys), .rst(rst),
        .k_valid(k_valid), .k_ch(k_ch), .k_code(k_out),
        .k_ready(mbd_ready), .bck(mbd_bck_w), .bck_b(bck_r_w), .lrck(mbd_lrck_w),
        .mbd(mbd_w), .mbd_b(mbd_b_w), .code_tog(mbd_tog), .ovf(mbd_ovf)
    );

    // MBD pins are driven from the MCLK domain: BCK = MCLK/4, data and BCK of each
    // bus switch on the same MCLK edge (BCK falling); the DAC latches on the rising
    // edge 2 MCLK later.  Bus A = L (J4), bus B = R (J6), each with its own FFs.
    wire              bck_l_m, bck_r_m, mute_force;
    wire signed [6:0] dat_l_m, dat_r_m;
    mbd_mclk_out mbd_io (
        .mclk(clk), .rst_25(rst),
        .code_l(mbd_w), .code_r(mbd_b_w), .code_tog(mbd_tog),
        .bck_l(bck_l_m), .bck_r(bck_r_m),
        .mbd_l(dat_l_m), .mbd_r(dat_r_m),
        .mute_force(mute_force)
    );

    // ---- AK4499EX control (SPI): fixed two chips, MSTBN=1 -------------------------
    wire pd_n, cs_n, cs_n_b_w, cclk_c, cdti_w;
    spi_init #(.HP(14)) spi (
        .clk(clk_sys), .rst(rst),
        .pd_n(pd_n), .cs_n(cs_n), .cs_n_b(cs_n_b_w),
        .cclk(cclk_c), .cdti(cdti_w), .done(spi_done)
    );

    // ---- pin glue (same map as the fixed dual-mono release) ------------------------
    assign j3_out[0] = i2s_bck;    // J3.1 K2  transport BCK (echo for the LA)
    assign j3_out[1] = i2s_lrck;   // J3.2 K1  transport LRCK
    assign j3_out[2] = i2s_din;    // J3.3 L1  transport DIN

    assign j3_hi[3:0]   = 4'd0;    // J3.13..16 free
    assign j3_hi[4]     = pd_n;    // J3.17 A1  PDN
    assign j3_hi[5]     = cs_n;    // J3.18 E1  CSN L
    assign j3_hi[6]     = cclk_c;  // J3.19 D1  CCLK
    assign j3_hi[7]     = cdti_w;  // J3.20 E3  CDTI
    assign j3_hi[15:8]  = 8'd0;    // J3.21..28 parked (old single-chip MBD bus)
    assign j3_hi[16]    = muten_q & ~mute_force; // J3.29 L8 MUTEN pin (forced low if clk_sys stops)

    assign j3_dbg[0] = stream_ok;      // J3.33
    assign j3_dbg[1] = fs_ok;          // J3.34
    assign j3_dbg[2] = in_tmo;         // J3.35
    assign j3_dbg[3] = slot_err;       // J3.36
    assign j3_dbg[4] = dsel[0];        // J3.37
    assign j3_dbg[5] = dsel[1];        // J3.38
    assign j3_dbg[6] = muten_q;        // J3.39
    assign j3_dbg[7] = spi_done;       // J3.40

    assign mbd_l[0] = bck_l_m;     assign mbd_l[1] = dat_l_m[0]; assign mbd_l[2] = dat_l_m[1];
    assign mbd_l[3] = dat_l_m[2];  assign mbd_l[4] = dat_l_m[3]; assign mbd_l[5] = dat_l_m[4];
    assign mbd_l[6] = dat_l_m[5];  assign mbd_l[7] = dat_l_m[6];
    assign mbd_r[0] = bck_r_m;     assign mbd_r[1] = dat_r_m[0]; assign mbd_r[2] = dat_r_m[1];
    assign mbd_r[3] = dat_r_m[2];  assign mbd_r[4] = dat_r_m[3]; assign mbd_r[5] = dat_r_m[4];
    assign mbd_r[6] = dat_r_m[5];  assign mbd_r[7] = dat_r_m[6];
    assign csn_r    = cs_n_b_w;
endmodule

`default_nettype wire
