// sdm_dbg — clean bring-up test for Tang Primer 25K (GW5A-25B)
// PLLA: 50 MHz -> VCO=1000 MHz (IDIV_SEL=0, FBDIV_SEL=0, MDIV_SEL=20) -> CLKOUT0 = 100 MHz
// NCO: phase steps once per LRCK period (97.656 kHz), STEP=2^30 -> sine 24.414 kHz
// UART dump: 8N1, 4340 clk/bit = 23041.5 baud; every 1023 LRCK periods: 6 ASCII hex digits + LF
//   frame on wire: start(0), D0..D7 (LSB first), stop(1)
//   dumped words cycle: 000000 -> 800040 -> 000000 -> 7FFFC0 (0, -8388544, 0, +8388544)
// rev B (verifier, 2026-11-15): fixed UART frame (no start bit), lost LF, registered TX,
//   reset from synchronized PLL LOCK. I2S block left as-is (see report, items I2S-1/I2S-2).
// J3: .1=BCK, .2=dump TX, .3=LRCK, .4=sine[23], .5=lock, .6=LRCK dup, .7=lock dup, .8=const HIGH

module sdm_dbg (
    input  clk,               // 50 MHz (E2)
    output wire [7:0] j3_out
);

wire gw_gnd = 1'b0;
wire clk100;
wire pll_lock;

PLLA pll_i (
    .LOCK(pll_lock),
    .CLKOUT0(clk100),
    .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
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
defparam pll_i.IDIV_SEL = 0;        // IDIV = 1
defparam pll_i.FBDIV_SEL = 0;       // FBDIV = 1
defparam pll_i.CLKFB_SEL = "INTERNAL";
defparam pll_i.ODIV0_SEL = 10;      // CLKOUT0 = VCO/10 = 100 MHz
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

// ---- reset: synchronized PLL LOCK (also keeps sim free of X) ----
reg [1:0] lock_s;
wire rst = ~lock_s[1];
always @(posedge clk100) lock_s <= {lock_s[0], pll_lock};

// ---- NCO: sample rate = LRCK (97.656 kHz) ----
reg [31:0] phase;
reg [23:0] sample_reg;
localparam [31:0] STEP = 32'h4000_0000;   // 2^30 -> sine = 97.656 kHz / 4 = 24.414 kHz

wire [9:0] rom_addr = phase[31:22];
wire [17:0] sin_rom;
sine_rom_lut rom_i (.addr(rom_addr), .data(sin_rom));
wire [23:0] sample_w = { sin_rom, 6'b000000 };   // 0x1FFFF<<6 = 0x7FFFC0, 0x20001<<6 = 0x800040

// ---- I2S counters + UART dump (ONE always for every reg) ----
reg [9:0] i2s_cnt;
reg [31:0] shreg;
reg bck_r, lrck_r;
localparam [15:0] DBT = 16'd4339;         // bit = DBT+1 = 4340 clks @100 MHz = 43.40 us -> 23041.5 baud
localparam [10:0] DUMP_DIV = 11'd1022;    // dump every DUMP_DIV+1 = 1023 LRCK periods
reg [10:0] dump_cnt;
reg [23:0] latched;
reg [2:0] dig_cnt;                        // index of NEXT char to load: 0..5 hex, 6 = LF, 7 = done
reg dump_busy;
reg baud_busy;
reg [9:0] shreg_d;                        // {stop, D7..D0, start}; shreg_d[0] is on the wire
reg [3:0] bitc_d;
reg [15:0] baud_cnt_d;
reg tx_r;                                 // registered UART output (glitch-free pin)

wire bck_edge  = (i2s_cnt[4:0] == 5'd0);    // each 32 clks
wire lrck_edge = (i2s_cnt[9:0] == 10'd0);   // each 1024 clks
wire slot_edge = (i2s_cnt[9:0] == 10'd512);

wire [3:0] nib = (dig_cnt == 3'd0) ? latched[23:20] :
                 (dig_cnt == 3'd1) ? latched[19:16] :
                 (dig_cnt == 3'd2) ? latched[15:12] :
                 (dig_cnt == 3'd3) ? latched[11:8]  :
                 (dig_cnt == 3'd4) ? latched[7:4]   : latched[3:0];
wire [7:0] ch_data = (dig_cnt == 3'd6) ? 8'h0A : (nib < 4'd10 ? (8'h30 + {4'b0, nib}) : (8'h37 + {4'b0, nib}));
wire uart_dump_tx = tx_r;

always @(posedge clk100) begin
    if (rst) begin
        i2s_cnt    <= 10'd0;
        phase      <= 32'd0;
        sample_reg <= 24'd0;
        shreg      <= 32'd0;
        bck_r      <= 1'b0;
        lrck_r     <= 1'b0;
        dump_cnt   <= 11'd0;
        latched    <= 24'd0;
        dig_cnt    <= 3'd0;
        dump_busy  <= 1'b0;
        baud_busy  <= 1'b0;
        shreg_d    <= 10'h3FF;
        bitc_d     <= 4'd0;
        baud_cnt_d <= 16'd0;
        tx_r       <= 1'b1;
    end else begin
        i2s_cnt <= i2s_cnt + 10'd1;
        if (lrck_edge) begin
            phase      <= phase + STEP;
            sample_reg <= sample_w;                       // value at the OLD phase
            dump_cnt   <= (dump_cnt == DUMP_DIV) ? 11'd0 : dump_cnt + 11'd1;
            if (dump_cnt == DUMP_DIV && !dump_busy) begin
                latched    <= sample_w;                   // same value as written to sample_reg
                dump_busy  <= 1'b1;
                dig_cnt    <= 3'd0;
                baud_busy  <= 1'b0;
            end
        end
        if (lrck_edge)      shreg <= {sample_reg, 8'b00000000};   // I2S load (L slot)
        else if (slot_edge) shreg <= {sample_reg, 8'b00000000};   // R slot
        else if (bck_edge)  shreg <= {shreg[30:0], 1'b0};         // 1 bit per BCK period
        bck_r  <= i2s_cnt[4];
        lrck_r <= i2s_cnt[9];
        // dump UART transmitter, 8N1
        if (dump_busy) begin
            if (!baud_busy) begin
                shreg_d    <= {1'b1, ch_data, 1'b0};   // FIX-1: stop|data|START (was {1'b0,ch_data} -> no start bit)
                baud_cnt_d <= 16'd0;
                bitc_d     <= 4'd0;
                baud_busy  <= 1'b1;
                dig_cnt    <= dig_cnt + 3'd1;          // 6 -> 7 after LF is loaded
            end
            else if (baud_cnt_d < DBT) baud_cnt_d <= baud_cnt_d + 16'd1;
            else begin
                baud_cnt_d <= 16'd0;
                shreg_d    <= {1'b1, shreg_d[9:1]};
                if (bitc_d == 4'd9) begin               // stop bit finished
                    baud_busy <= 1'b0;
                    if (dig_cnt == 3'd7) dump_busy <= 1'b0;   // FIX-2: end AFTER LF is sent (was at LF load)
                end
                else bitc_d <= bitc_d + 4'd1;
            end
        end
        tx_r <= (dump_busy && baud_busy) ? shreg_d[0] : 1'b1;   // FIX-3: registered output
    end
end

// ---- outputs on J3 (all in clk100 domain) ----
assign j3_out[0] = bck_r;        // J3.1 -> CH4/D3: BCK 3.125 MHz
assign j3_out[1] = uart_dump_tx; // J3.2 -> CH7/D6: UART dump
assign j3_out[2] = lrck_r;       // J3.3 -> CH8/D2: LRCK 97.656 kHz
assign j3_out[3] = sample_reg[23]; // J3.4 -> CH5/D4: sine MSB
assign j3_out[4] = pll_lock;     // J3.5 -> CH6/D5: PLL lock
assign j3_out[5] = lrck_r;       // J3.6 -> CH1/D0: LRCK duplicate
assign j3_out[6] = pll_lock;     // J3.7 -> CH2/D1: lock duplicate
assign j3_out[7] = 1'b1;         // J3.8 -> CH3/D2: const HIGH

endmodule
