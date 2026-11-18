// ============================================================================
//  i2s_dbg — debug "listen" build: 1 kHz NCO -> dt_chain -> cic128 -> i2s_tx
//  fs = 25 MHz/1024 = 24.414 kHz, BCK = 25 MHz/16 = 1.5625 MHz (64*fs),
//  modulator = 25 MHz/8 = 3.125 MHz (128*fs, matches dt_chain MS=8).
//  J3.1/2/3 = BCK/DIN/LRCK for the logic analyser; J3.13/14/15 (C2/B2/F1)
//  carry the same three signals for the PCM5102A.
// ============================================================================
`default_nettype none

module i2s_dbg (
    input  wire       clk,
    output wire [7:0] j3_out,
    output wire       dac_bck,
    output wire       dac_lrck,
    output wire       dac_din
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
    defparam pll_i.FCLKIN = "50";
    defparam pll_i.CLKFB_SEL = "INTERNAL";
    defparam pll_i.MDIV_SEL = 20;       // VCO 1000 MHz
    defparam pll_i.ODIV0_SEL = 40;      // 25 MHz
    defparam pll_i.CLKOUT0_EN = "TRUE";

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    // ---- 1 kHz test tone: ROM address step 42 (1024 points) ----
    reg [9:0]  addr;
    wire [17:0] sin_rom;
    sine_rom_lut rom_i (.addr(addr), .data(sin_rom));
    wire signed [23:0] pcm_src = {sin_rom, 6'b000000};

    reg  [9:0] tick;                    // fs = clk25/1024 = 24.414 kHz
    wire       fs_tick = (tick == 10'd0);
    reg        pending;

    wire               pcm_ready;
    wire signed [7:0]  k_out;
    wire               k_valid, k_ch;

    dt_chain #(.MS(8)) chain (
        .clk(clk25), .rst(rst),
        .pcm_valid(pending && pcm_ready), .pcm_ch(1'b0), .pcm(pcm_src),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(), .dbg_ich(), .dbg_xint(), .dbg_v0(), .dbg_v1()
    );

    always @(posedge clk25) begin
        if (rst) begin
            tick <= 10'd0; addr <= 10'd0; pending <= 1'b0;
        end else begin
            tick <= tick + 10'd1;
            if (fs_tick) pending <= 1'b1;
            if (pending && pcm_ready) begin
                pending <= 1'b0;
                addr    <= addr + 10'd64;
            end
        end
    end

    // ---- CIC decimator 128 (N=4) ----
    wire signed [23:0] pcm;
    wire               pcm_stb;
    cic128 #(.N(4), .R(128), .OS(16)) cic (
        .clk(clk25), .rst(rst), .k(k_out), .k_stb(k_valid),
        .pcm(pcm), .pcm_stb(pcm_stb)
    );

    // ---- I2S transmitter ----
    reg signed [23:0] pcm_l, pcm_r;
    reg               pcm_load;
    always @(posedge clk25) begin
        if (rst) begin
            pcm_l <= 24'sd0; pcm_r <= 24'sd0; pcm_load <= 1'b0;
        end else begin
            pcm_load <= pcm_stb;
            if (pcm_stb) begin
                pcm_l <= pcm;
                pcm_r <= pcm;
            end
        end
    end

    wire bck, lrck, sdout;
    i2s_tx #(.DIV(16)) tx (
        .clk(clk25), .rst(rst), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_stb(pcm_load),
        .bck(bck), .lrck(lrck), .sdout(sdout)
    );

    assign j3_out[0] = bck;
    assign j3_out[1] = sdout;
    assign j3_out[2] = lrck;
    assign j3_out[3] = k_out[6];
    assign j3_out[4] = pll_lock;
    assign j3_out[5] = pcm_stb;
    assign j3_out[6] = pending;
    assign j3_out[7] = 1'b1;

    assign dac_bck  = bck;
    assign dac_lrck = lrck;
    assign dac_din  = sdout;


endmodule

`default_nettype wire
