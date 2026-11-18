// Tang Primer 25K — Phase 1 check task v2: parallel-to-serial + PLL + I2S out
// PLLA: 50 MHz -> VCO=1000 MHz (IDIV=1, FBDIV=1, MDIV_SEL=20) -> CLKOUT0 = 100 MHz
// NCO CORRECTED: phase accumulates ONCE PER SAMPLE (at LRCK edge, 97.656 kHz),
//   not every clock — sample register holds the value for the whole slot.
// STEP = 2^30 -> sine frequency = 97.656 kHz / 4 = 24.414 kHz.
// I2S: BCK 3.125 MHz, LRCK 97.656 kHz, SD = 24-bit MSB-first in 32-bit slot.
// J3: .1=BCK, .2=SD, .3=LRCK, .4=sine[23], .5=lock, .6=LRCK dup, .7=const1, .8=const0

module test_i2s (
    input  clk,               // 50 MHz (E2) -> PLL input
    output wire [7:0] j3_out
);

wire gw_gnd = 1'b0;
wire clk100;
wire pll_lock;

PLLA pll_i (
    .LOCK(pll_lock),
    .CLKOUT0(clk100),
    .CLKOUT1(),
    .CLKOUT2(),
    .CLKOUT3(),
    .CLKOUT4(),
    .CLKOUT5(),
    .CLKOUT6(),
    .CLKFBOUT(),
    .MDRDO(),
    .CLKIN(clk),
    .CLKFB(gw_gnd),
    .RESET(gw_gnd),
    .PLLPWD(gw_gnd),
    .RESET_I(gw_gnd),
    .RESET_O(gw_gnd),
    .PSSEL({3{gw_gnd}}),
    .PSDIR(gw_gnd),
    .PSPULSE(gw_gnd),
    .SSCPOL(gw_gnd),
    .SSCON(gw_gnd),
    .SSCMDSEL({6{gw_gnd}}),
    .SSCMDSEL_FRAC({3{gw_gnd}}),
    .MDCLK(gw_gnd),
    .MDOPC({2{gw_gnd}}),
    .MDAINC(gw_gnd),
    .MDWDI({8{gw_gnd}})
);

defparam pll_i.FCLKIN = "50";
defparam pll_i.IDIV_SEL = 0;
defparam pll_i.FBDIV_SEL = 0;
defparam pll_i.CLKFB_SEL = "INTERNAL";
defparam pll_i.ODIV0_SEL = 10;
defparam pll_i.ODIV0_FRAC_SEL = 0;
defparam pll_i.ODIV1_SEL = 8;
defparam pll_i.ODIV2_SEL = 8;
defparam pll_i.ODIV3_SEL = 8;
defparam pll_i.ODIV4_SEL = 8;
defparam pll_i.ODIV5_SEL = 8;
defparam pll_i.ODIV6_SEL = 8;
defparam pll_i.MDIV_SEL = 20;       // MDIV = MDIV_SEL: VCO = 50*1*1*20 = 1000 MHz
defparam pll_i.MDIV_FRAC_SEL = 0;
defparam pll_i.CLKOUT0_EN = "TRUE";
defparam pll_i.CLKOUT1_EN = "FALSE";
defparam pll_i.CLKOUT2_EN = "FALSE";
defparam pll_i.CLKOUT3_EN = "FALSE";
defparam pll_i.CLKOUT4_EN = "FALSE";
defparam pll_i.CLKOUT5_EN = "FALSE";
defparam pll_i.CLKOUT6_EN = "FALSE";
defparam pll_i.CLKOUT0_DT_DIR = 1'b1;
defparam pll_i.CLKOUT1_DT_DIR = 1'b1;
defparam pll_i.CLKOUT2_DT_DIR = 1'b1;
defparam pll_i.CLKOUT3_DT_DIR = 1'b1;
defparam pll_i.CLK0_IN_SEL = 1'b0;
defparam pll_i.CLK0_OUT_SEL = 1'b0;
defparam pll_i.CLK1_IN_SEL = 1'b0;
defparam pll_i.CLK1_OUT_SEL = 1'b0;
defparam pll_i.CLK2_IN_SEL = 1'b0;
defparam pll_i.CLK2_OUT_SEL = 1'b0;
defparam pll_i.CLK3_IN_SEL = 2'b00;
defparam pll_i.CLK4_IN_SEL = 2'b00;
defparam pll_i.CLK4_OUT_SEL = 1'b0;
defparam pll_i.CLK5_IN_SEL = 1'b0;
defparam pll_i.CLK5_OUT_SEL = 1'b0;
defparam pll_i.CLK6_IN_SEL = 1'b0;
defparam pll_i.CLK6_OUT_SEL = 1'b0;
defparam pll_i.CLKOUT0_PE_COARSE = 0;
defparam pll_i.CLKOUT0_PE_FINE = 0;
defparam pll_i.CLKOUT1_PE_COARSE = 0;
defparam pll_i.CLKOUT1_PE_FINE = 0;
defparam pll_i.CLKOUT2_PE_COARSE = 0;
defparam pll_i.CLKOUT2_PE_FINE = 0;
defparam pll_i.CLKOUT3_PE_COARSE = 0;
defparam pll_i.CLKOUT3_PE_FINE = 0;
defparam pll_i.CLKOUT4_PE_COARSE = 0;
defparam pll_i.CLKOUT4_PE_FINE = 0;
defparam pll_i.CLKOUT5_PE_COARSE = 0;
defparam pll_i.CLKOUT5_PE_FINE = 0;
defparam pll_i.CLKOUT6_PE_COARSE = 0;
defparam pll_i.CLKOUT6_PE_FINE = 0;
defparam pll_i.DE0_EN = "FALSE";
defparam pll_i.DE1_EN = "FALSE";
defparam pll_i.DE2_EN = "FALSE";
defparam pll_i.DE3_EN = "FALSE";
defparam pll_i.DE4_EN = "FALSE";
defparam pll_i.DE5_EN = "FALSE";
defparam pll_i.DE6_EN = "FALSE";
defparam pll_i.DYN_DPA_EN = "FALSE";
defparam pll_i.DYN_PE0_SEL = "FALSE";
defparam pll_i.DYN_PE1_SEL = "FALSE";
defparam pll_i.DYN_PE2_SEL = "FALSE";
defparam pll_i.DYN_PE3_SEL = "FALSE";
defparam pll_i.DYN_PE4_SEL = "FALSE";
defparam pll_i.DYN_PE5_SEL = "FALSE";
defparam pll_i.DYN_PE6_SEL = "FALSE";
defparam pll_i.RESET_I_EN = "FALSE";
defparam pll_i.RESET_O_EN = "FALSE";
defparam pll_i.SSC_EN = "FALSE";
defparam pll_i.CLKOUT0_DT_STEP = 0;
defparam pll_i.CLKOUT1_DT_STEP = 0;
defparam pll_i.CLKOUT2_DT_STEP = 0;
defparam pll_i.CLKOUT3_DT_STEP = 0;

// ---- NCO: phase steps once per sample (LRCK edge), STEP = 2^30 ----
// sine frequency = 97.656 kHz / 4 = 24.414 kHz
reg [31:0] phase;
reg [23:0] sample_reg;
initial begin phase = 32'h0; sample_reg = 24'h0; end
localparam [31:0] STEP = 32'h4000_0000;   // 2^30

wire [9:0] rom_addr = phase[31:22];
wire [17:0] sin_rom;
sine_rom_lut rom_i (.addr(rom_addr), .data(sin_rom));
wire [23:0] sample_w = { sin_rom, 6'b000000 };

// ---- I2S (clk100 domain) ----
reg [9:0] i2s_cnt;
reg [31:0] shreg;
reg bck_r, lrck_r, sd_r;

wire bck_edge  = (i2s_cnt[4:0] == 5'd0);    // each 32 clks
wire lrck_edge = (i2s_cnt[9:0] == 10'd0);   // each 1024 clks
wire slot_edge = (i2s_cnt[9:0] == 10'd512); // second half of frame

always @(posedge clk100) begin
    i2s_cnt <= i2s_cnt + 10'd1;
    if (lrck_edge) begin
        phase      <= phase + STEP;          // one sample per LRCK period
        sample_reg <= sample_w;              // value at the previous phase
    end
    if (lrck_edge)      shreg <= {sample_reg, 8'b00000000};
    else if (slot_edge) shreg <= {sample_reg, 8'b00000000};
    else if (bck_edge)  shreg <= {shreg[30:0], 1'b0};
    sd_r   <= shreg[31];
    bck_r  <= i2s_cnt[4];
    lrck_r <= i2s_cnt[9];
end

// ---- outputs on J3 (all in clk100 domain, no CDC) ----
assign j3_out[0] = bck_r;        // J3.1 -> CH4/D3: BCK 3.125 MHz
assign j3_out[1] = uart_dump_tx;  // J3.2 -> CH7/D6: UART hex-dump 115200
assign j3_out[2] = lrck_r;       // J3.3 -> CH8/D2: LRCK
assign j3_out[3] = sample_reg[23]; // J3.4 -> CH5/D4: sine MSB
assign j3_out[4] = pll_lock;     // J3.5 -> CH6/D5: PLL lock
assign j3_out[5] = lrck_r;       // J3.6 -> CH1/D0: LRCK duplicate (demod reference)
assign j3_out[6] = 1'b1;         // J3.7 -> CH2/D1: const HIGH
assign j3_out[7] = 1'b0;         // J3.8 -> CH3/D2: const LOW
// ---- UART hex-dump of samples (dbg-block prototype) ----
// Every 127 slots: latch sample_reg, transmit 6 ASCII hex digits + LF @115200.
// 7 chars * 10 bits = 608 us; dump period = 127*1024*10ns = 1.30 ms - fits.
reg [10:0] dump_cnt;
reg [23:0] latched;
reg [2:0] dig_cnt;
reg dump_busy;
reg baud_busy;
reg [9:0] shreg_d;
reg [3:0] bitc_d;
reg [15:0] baud_cnt_d;

wire [3:0] nib = (dig_cnt == 3'd0) ? latched[23:20] :
                 (dig_cnt == 3'd1) ? latched[19:16] :
                 (dig_cnt == 3'd2) ? latched[15:12] :
                 (dig_cnt == 3'd3) ? latched[11:8]  :
                 (dig_cnt == 3'd4) ? latched[7:4]   : latched[3:0];
wire [7:0] ch_data = (dig_cnt == 3'd6) ? 8'h0A : (nib < 4'd10 ? (8'h30 + {4'b0, nib}) : (8'h37 + {4'b0, nib}));
wire uart_dump_tx = (dump_busy && baud_busy) ? shreg_d[0] : 1'b1;

always @(posedge clk100) begin
    dump_cnt <= dump_cnt + 11'd1;
    if (lrck_edge) begin
        if (dump_cnt == 11'd1022) begin
            dump_cnt   <= 11'd0;
            latched    <= sample_reg;
            dump_busy  <= 1'b1;
            dig_cnt    <= 3'd0;
            baud_busy  <= 1'b0;
            baud_cnt_d <= 16'd0;
            bitc_d     <= 4'd0;
        end
    end
    if (dump_busy) begin
        if (!baud_busy) begin
            shreg_d    <= {1'b0, ch_data};
            baud_cnt_d <= 16'd0;
            bitc_d     <= 4'd0;
            baud_busy  <= 1'b1;
            if (dig_cnt == 3'd6) dump_busy <= 1'b0;
            else dig_cnt <= dig_cnt + 3'd1;
        end
        else if (baud_cnt_d < 16'd4339) baud_cnt_d <= baud_cnt_d + 16'd1;
        else begin
            baud_cnt_d <= 16'd0;
            shreg_d    <= {1'b1, shreg_d[9:1]};
            if (bitc_d == 4'd9) baud_busy <= 1'b0;
            else bitc_d <= bitc_d + 4'd1;
        end
    end
end

endmodule