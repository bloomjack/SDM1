// ============================================================================
//  dac_noasrc_top - resource probe: the release path WITHOUT the ASRC.
//  PCM comes from the top ports (44.1 kHz, interleaved L/R one sample per valid)
//  straight into pcm_sdm_chain; everything else is the release path:
//  PLLA 112.896 -> fade/fault -> pcm_sdm_chain (gain, x128, 2x SDM) -> mbd_out, SPI.
//  Not a product image: only for measuring what the ASRC costs.
// ============================================================================
`default_nettype none

module dac_noasrc_top (
    input  wire        clk,
    input  wire        i2s_bck,        // kept for the CST; unused here
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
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
    defparam pll_i.MDIV_SEL = 40;
    defparam pll_i.ODIV0_SEL = 8;
    defparam pll_i.CLKOUT0_EN = "TRUE";

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    reg  [11:0] tick;
    wire        fs_tick_now = (tick == 12'd0);
    reg         fs_tick;
    always @(posedge clk25) begin
        if (rst) begin tick <= 12'd0; fs_tick <= 1'b0; end
        else begin
            tick    <= (tick == 12'd2559) ? 12'd0 : tick + 12'd1;
            fs_tick <= fs_tick_now;
        end
    end

    // PCM probe source: no new pins. din is external (cannot be constant-folded),
    // valid = fs_tick, channel toggles at fs -> both L/R SDM paths stay alive.
    wire signed [23:0] pcm = {24{i2s_din}};
    wire               pcm_valid = fs_tick;
    wire               pcm_ready;
    reg                pcm_ch_r;
    always @(posedge clk25) begin
        if (rst) pcm_ch_r <= 1'b0;
        else if (fs_tick) pcm_ch_r <= ~pcm_ch_r;
    end

    wire        spi_done, fault_kill;
    wire [1:0]  fault_level;
    wire [7:0]  fault_src;
    wire [17:0] gain_r;
    wire        muten_r;
    wire [2:0]  fade_state;
    wire        dt_ovf, mbd_ovf, sdm_sat;
    wire signed [7:0] k_out;
    wire        k_valid, k_ch;

    fade_muten fade (
        .clk(clk25), .rst(rst), .tick(fs_tick),
        .stream_ok(1'b1), .spi_done(spi_done),
        .gain(gain_r), .unmute(muten_r), .state(fade_state), .kill(fault_kill)
    );

    fault_agg fagg (.clk(clk25), .rst(rst), .tick(fs_tick),
        .run(1'b1),
        .core_udf(1'b0), .core_ovf(1'b0), .core_late(1'b0), .rx_ovf(1'b0), .slot_err(1'b0),
        .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat),
        .kill(fault_kill), .level(fault_level), .src(fault_src));

    pcm_sdm_chain #(.MS_DIV(10)) chain (
        .clk(clk25), .rst(rst),
        .pcm_valid(pcm_valid), .pcm_ch(pcm_ch_r), .pcm(pcm), .gain(gain_r),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(), .dbg_ich(), .dbg_xint(), .dbg_v0(), .dbg_v1(),
        .dbg_idata(), .dbg_empty(), .dbg_afull(),
        .ovf(dt_ovf), .sdm_sat(sdm_sat)
    );

    wire              mbd_bck_w, mbd_bck_b_w, mbd_lrck_w, mbd_ready;
    wire signed [6:0] mbd_w, mbd_b_w;
    mbd_out #(.HALF(10), .LRCK_BCK(128), .PHASE(0)) mbd (
        .clk(clk25), .rst(rst),
        .k_valid(k_valid), .k_ch(k_ch), .k_code(k_out),
        .k_ready(mbd_ready), .bck(mbd_bck_w), .bck_b(mbd_bck_b_w), .lrck(mbd_lrck_w),
        .mbd(mbd_w), .mbd_b(mbd_b_w), .ovf(mbd_ovf)
    );

    wire pd_n, cs_n, cs_n_b_w, sclk_c, mosi_w;
    spi_init #(.HP(14)) spi (
        .clk(clk25), .rst(rst),
        .pd_n(pd_n), .cs_n(cs_n), .cs_n_b(cs_n_b_w),
        .cclk(sclk_c), .cdti(mosi_w), .done(spi_done)
    );

    // release pin glue (same as dac_top DBG_MBD=0)
    assign j3_out    = 8'd0;
    assign j3_dbg    = 8'd0;
    assign j3_hi[0]  = 1'b0;
    assign j3_hi[1]  = 1'b0;
    assign j3_hi[2]  = 1'b0;
    assign j3_hi[3]  = 1'b0;
    assign j3_hi[4]  = pd_n;
    assign j3_hi[5]  = cs_n;
    assign j3_hi[6]  = sclk_c;
    assign j3_hi[7]  = mosi_w;
    assign j3_hi[8]  = 1'b0;
    assign j3_hi[9]  = 1'b0;
    assign j3_hi[10] = 1'b0;
    assign j3_hi[11] = 1'b0;
    assign j3_hi[12] = 1'b0;
    assign j3_hi[13] = 1'b0;
    assign j3_hi[14] = 1'b0;
    assign j3_hi[15] = 1'b0;
    assign j3_hi[16] = muten_r;

    assign mbd_l[0] = mbd_bck_w;   assign mbd_l[1] = mbd_w[0]; assign mbd_l[2] = mbd_w[1];
    assign mbd_l[3] = mbd_w[2];    assign mbd_l[4] = mbd_w[3]; assign mbd_l[5] = mbd_w[4];
    assign mbd_l[6] = mbd_w[5];    assign mbd_l[7] = mbd_w[6];
    assign mbd_r[0] = mbd_bck_b_w; assign mbd_r[1] = mbd_b_w[0]; assign mbd_r[2] = mbd_b_w[1];
    assign mbd_r[3] = mbd_b_w[2];  assign mbd_r[4] = mbd_b_w[3]; assign mbd_r[5] = mbd_b_w[4];
    assign mbd_r[6] = mbd_b_w[5];  assign mbd_r[7] = mbd_b_w[6];
    assign csn_r    = cs_n_b_w;
endmodule

`default_nettype wire
