// ============================================================================
//  sdm_dbg — phase-2 bring-up on Tang Primer 25K (GW5A-25B)
//
//  Chain: NCO sine (ROM) -> sdm_core (5th order, 7-bit) -> UART dump of k_out.
//
//  Clock: PLLA VCO=1000 MHz, ODIV0=40 -> clk25 = 25 MHz (single clock domain).
//  I2S: BCK = 25 MHz/8 = 3.125 MHz, LRCK = 25 MHz/256 = 97.656 kHz (unchanged rates).
//  NCO (display only): phase += 2^23 per LRCK -> sine 190.73 Hz on J3.4 (sample sign).
//  Modulator test: every dump the core is reset and fed ROM[0,4,8,..] (one full sine
//       cycle per 256-sample block), so each block is reproducible from zero states.
//  Modulator input: x_int = (ROM<<6) * 63 / 2 (exact, LSB units of the golden model).
//  UART: 8N1, 25 clk/bit @25 MHz = 1 Mbaud. Every 1023 LRCK (~10.476 ms):
//        capture 256 consecutive k_out samples, then send 512 ASCII hex chars
//        (MSB nibble first, two's complement 8-bit) + LF. Packet ~5.13 ms.
//
//  J3 (unchanged pin mapping):
//    .1 BCK 3.125 MHz   .2 uart_dump_tx (1 Mbaud)   .3 LRCK 97.656 kHz
//    .4 sine MSB (input sample sign, 190.73 Hz square)
//    .5 PLL LOCK        .6 LRCK dup                 .7 k_out[7] (modulator output sign)
//    .8 const HIGH
// ============================================================================
`default_nettype none

module sdm_dbg (
    input  wire       clk,               // 50 MHz (E2)
    output wire [7:0] j3_out
);

    wire gw_gnd = 1'b0;
    wire clk25;
    wire pll_lock;

    PLLA pll_i (
        .LOCK(pll_lock),
        .CLKOUT0(clk25),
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
    defparam pll_i.ODIV0_SEL = 40;      // CLKOUT0 = VCO/40 = 25 MHz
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

    // ---- reset: synchronized PLL LOCK ----
    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    // ---- NCO: one new sample per LRCK (97.656 kHz) ----
    reg [31:0] phase;
    reg [23:0] sample_reg;
    localparam [31:0] STEP = 32'h0080_0000;   // 2^23 -> ROM addr step 2 -> sine 190.73 Hz

    wire [9:0]  rom_addr = phase[31:22];
    wire [17:0] sin_rom;
    sine_rom_lut rom_i (.addr(rom_addr), .data(sin_rom));
    wire [23:0] sample_w = { sin_rom, 6'b000000 };

    // modulator test input: block of 256 samples ROM[0,4,8,..] (one sine cycle), states reset per block
    reg  [9:0]  blk_addr;
    wire [17:0] blk_rom;
    sine_rom_lut rom_t (.addr(blk_addr), .data(blk_rom));
    wire [23:0] blk_sample = { blk_rom, 6'b000000 };
    wire signed [30:0] x_prod = $signed(blk_sample) * 31'sd63;
    wire signed [28:0] x_int  = x_prod[29:1];
    reg         core_rst;

    // ---- I2S / sample tick ----
    reg [7:0]  i2s_cnt;
    reg [31:0] shreg;
    reg        bck_r, lrck_r;

    wire bck_edge  = (i2s_cnt[2:0] == 3'd0);   // every 8 clk  -> 3.125 MHz
    wire lrck_edge = (i2s_cnt == 8'd0);        // every 256 clk -> 97.656 kHz
    wire slot_edge = (i2s_cnt == 8'd128);

    // ---- modulator ----
    wire signed [7:0] k_out;
    wire              k_valid;

    sdm_core core_i (
        .clk(clk25), .rst(rst | core_rst), .in_valid(lrck_edge), .x_in(x_int),
        .k_out(k_out), .out_valid(k_valid)
    );

    // ---- UART k-dump: 256 samples -> 512 hex chars + LF, 1 Mbaud ----
    parameter  N        = 256;
    localparam [15:0] DBT = 16'd24;           // 25 clk/bit @25 MHz = 1 us -> 1 Mbaud
    parameter  [10:0] DUMP_DIV = 11'd1022;    // dump every 1023 LRCK periods
    localparam [9:0]  CEND     = 2*N;         // last char index of the hex payload (2*N chars)
    localparam [9:0]  CEND1    = CEND + 10'd1; // LF index; TX is done after it

    reg [10:0] dump_cnt;
    reg [7:0]  kmem [0:N-1];
    reg [8:0]  widx;
    reg [9:0]  cidx;
    reg [1:0]  st;                            // 0 idle, 1 capture, 2 transmit
    reg        baud_busy;
    reg [9:0]  shreg_d;
    reg [3:0]  bitc_d;
    reg [15:0] baud_cnt_d;
    reg        tx_r;

    wire [8:0] ridx    = (cidx >= CEND) ? 9'd0 : cidx[8:1];
    wire [7:0] membyte = kmem[ridx];
    wire [3:0] nib     = cidx[0] ? membyte[3:0] : membyte[7:4];
    wire [7:0] ch_data = (cidx >= CEND) ? 8'h0A :
                         (nib < 4'd10 ? (8'h30 + {4'b0, nib}) : (8'h37 + {4'b0, nib}));
    wire       tx      = tx_r;

    always @(posedge clk25) begin
        if (rst) begin
            i2s_cnt    <= 8'd0;
            phase      <= 32'd0;
            sample_reg <= 24'd0;
            shreg      <= 32'd0;
            bck_r      <= 1'b0;
            lrck_r     <= 1'b0;
            dump_cnt   <= 11'd0;
            widx       <= 9'd0;
            cidx       <= 10'd0;
            st         <= 2'd0;
            core_rst   <= 1'b0;
            blk_addr   <= 10'd0;
            baud_busy  <= 1'b0;
            shreg_d    <= 10'h3FF;
            bitc_d     <= 4'd0;
            baud_cnt_d <= 16'd0;
            tx_r       <= 1'b1;
        end else begin
            i2s_cnt <= i2s_cnt + 8'd1;
            core_rst <= 1'b0;                            // one-cycle pulse, set below on trigger

            if (lrck_edge) begin
                phase      <= phase + STEP;
                sample_reg <= sample_w;                   // value at the OLD phase
                dump_cnt   <= (dump_cnt == DUMP_DIV) ? 11'd0 : dump_cnt + 11'd1;
                if (dump_cnt == DUMP_DIV && st == 2'd0) begin
                    st        <= 2'd3;                    // ARM: reset the core for one cycle
                    widx      <= 9'd0;
                    cidx      <= 10'd0;
                    baud_busy <= 1'b0;
                    core_rst  <= 1'b1;
                    blk_addr  <= 10'd0;
                end
            end

            if (lrck_edge)      shreg <= {sample_reg, 8'b00000000};   // I2S load (L slot)
            else if (slot_edge) shreg <= {sample_reg, 8'b00000000};   // R slot
            else if (bck_edge)  shreg <= {shreg[30:0], 1'b0};

            bck_r  <= i2s_cnt[2];
            lrck_r <= i2s_cnt[7];

            if ((st == 2'd3 || st == 2'd1) && lrck_edge) blk_addr <= blk_addr + 10'd4;
            if (st == 2'd3 && lrck_edge) st <= 2'd1;      // first block sample is ROM[0]

            // capture 256 consecutive modulator outputs
            if (st == 2'd1 && k_valid) begin
                kmem[widx[7:0]] <= k_out;
                if (widx == N - 1) begin
                    st   <= 2'd2;
                    cidx <= 10'd0;
                end else begin
                    widx <= widx + 9'd1;
                end
            end

            // 8N1 transmitter
            if (st == 2'd2) begin
                if (!baud_busy) begin
                    shreg_d    <= {1'b1, ch_data, 1'b0};      // stop | data | start
                    baud_cnt_d <= 16'd0;
                    bitc_d     <= 4'd0;
                    baud_busy  <= 1'b1;
                    cidx       <= cidx + 10'd1;
                end else if (baud_cnt_d < DBT) begin
                    baud_cnt_d <= baud_cnt_d + 16'd1;
                end else begin
                    baud_cnt_d <= 16'd0;
                    shreg_d    <= {1'b1, shreg_d[9:1]};
                    if (bitc_d == 4'd9) begin              // stop bit finished
                        baud_busy <= 1'b0;
                        if (cidx == CEND1) st <= 2'd0;   // LF was the last char
                    end else begin
                        bitc_d <= bitc_d + 4'd1;
                    end
                end
            end

            tx_r <= (st == 2'd2 && baud_busy) ? shreg_d[0] : 1'b1;
        end
    end

    // ---- J3 outputs ----
    assign j3_out[0] = bck_r;                       // J3.1 BCK
    assign j3_out[1] = tx;                          // J3.2 UART k-dump
    assign j3_out[2] = lrck_r;                      // J3.3 LRCK
    assign j3_out[3] = sample_reg[23];              // J3.4 input sample sign
    assign j3_out[4] = pll_lock;                    // J3.5 LOCK
    assign j3_out[5] = lrck_r;                      // J3.6 LRCK dup
    assign j3_out[6] = k_out[7];                    // J3.7 modulator output sign
    assign j3_out[7] = 1'b1;                        // J3.8 const HIGH

endmodule

`default_nettype wire
