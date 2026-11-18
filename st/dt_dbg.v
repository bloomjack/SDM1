// ============================================================================
//  dt_dbg — stereo hardware bring-up of PCM -> gain -> interp x128 -> SDM
//
//  Each round: reset the chain, feed 256 stereo pairs (L then R) from the test
//  ROMs, capture 256 k-codes per channel starting at CAP_OFF, then dump
//  2*N_CAP hex chars of L followed by 2*N_CAP of R + LF at 1 Mbaud.
// ============================================================================
`default_nettype none

module dt_dbg #(
    parameter integer N_CAP  = 256,
    parameter [15:0]  CAP_OFF = 16'd8192,
    parameter [23:0]  COOL    = 24'd750000
) (
    input  wire       clk,
    output wire [7:0] j3_out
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
    defparam pll_i.IDIV_SEL = 0;
    defparam pll_i.FBDIV_SEL = 0;
    defparam pll_i.CLKFB_SEL = "INTERNAL";
    defparam pll_i.ODIV0_SEL = 40;
    defparam pll_i.ODIV0_FRAC_SEL = 0;
    defparam pll_i.ODIV1_SEL = 8;
    defparam pll_i.ODIV2_SEL = 8;
    defparam pll_i.ODIV3_SEL = 8;
    defparam pll_i.ODIV4_SEL = 8;
    defparam pll_i.ODIV5_SEL = 8;
    defparam pll_i.ODIV6_SEL = 8;
    defparam pll_i.MDIV_SEL = 20;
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

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    // ---- chain ----
    reg  [8:0]  paddr;
    reg         pch;
    reg         chain_rst;
    wire [23:0] pcm_rom_l, pcm_rom_r;
    wire        pcm_ready;
    wire signed [7:0]  k_out;
    wire        k_valid, k_ch;

    pcm_rom   rom_l (.addr(paddr[7:0]), .data(pcm_rom_l));
    pcm_rom_r rom_r (.addr(paddr[7:0]), .data(pcm_rom_r));

    reg [1:0] st;                       // 0 wait, 1 reset, 2 feed, 3 dump
    reg       fed;
    wire pcm_valid = (st == 2'd2) && !fed;

    dt_chain chain (
        .clk(clk25), .rst(rst | chain_rst),
        .pcm_valid(pcm_valid), .pcm_ch(pch),
        .pcm(pch ? pcm_rom_r : pcm_rom_l), .pcm_ready(pcm_ready),
        .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch)
    );

    // ---- per-channel capture ----
    reg [15:0] kidx_l, kidx_r;
    reg [8:0]  wp_l, wp_r;
    reg [7:0]  kmem_l [0:255];
    reg [7:0]  kmem_r [0:255];

    wire cap_done = (kidx_l >= (CAP_OFF + N_CAP)) && (kidx_r >= (CAP_OFF + N_CAP));
    wire feed_done = fed;

    // ---- UART dump (1 Mbaud at 25 MHz) ----
    localparam [15:0] DBT  = 16'd24;
    localparam [10:0] CEND = 4 * N_CAP;          // L payload + R payload
    reg [10:0] cidx;
    reg        baud_busy;
    reg [9:0]  shreg_d;
    reg [3:0]  bitc_d;
    reg [15:0] baud_cnt_d;
    reg        tx_r;

    wire       second  = (cidx >= (2 * N_CAP));   // 1 = R half
    wire [10:0] cidx2  = second ? (cidx - (2 * N_CAP)) : cidx;
    wire [8:0] ridx    = (cidx2 >= (2 * N_CAP)) ? 9'd0 : cidx2[8:1];
    wire [7:0] membyte = second ? kmem_r[ridx] : kmem_l[ridx];
    wire [3:0] nib     = cidx2[0] ? membyte[3:0] : membyte[7:4];
    wire [7:0] ch_data = (cidx >= CEND) ? 8'h0A :
                         (nib < 4'd10 ? (8'h30 + {4'b0, nib}) : (8'h37 + {4'b0, nib}));

    reg [23:0] cool;

    always @(posedge clk25) begin
        if (rst) begin
            st <= 2'd0; paddr <= 9'd0; pch <= 1'b0; fed <= 1'b0; chain_rst <= 1'b0;
            kidx_l <= 16'd0; kidx_r <= 16'd0; wp_l <= 9'd0; wp_r <= 9'd0;
            cidx <= 11'd0; baud_busy <= 1'b0; shreg_d <= 10'h3FF; bitc_d <= 4'd0;
            baud_cnt_d <= 16'd0; tx_r <= 1'b1; cool <= 24'd0;
        end else begin
            chain_rst <= 1'b0;
            case (st)
            2'd0: begin
                if (cool == COOL) begin               // 30 ms by default
                    st <= 2'd1; chain_rst <= 1'b1; cool <= 24'd0;
                    paddr <= 9'd0; pch <= 1'b0; kidx_l <= 16'd0; kidx_r <= 16'd0;
                    wp_l <= 9'd0; wp_r <= 9'd0; cidx <= 11'd0;
                end else cool <= cool + 24'd1;
            end
            2'd1: begin
                st <= 2'd2;
                paddr <= 9'd0; pch <= 1'b0; kidx_l <= 16'd0; kidx_r <= 16'd0;
                wp_l <= 9'd0; wp_r <= 9'd0;
            end
            2'd2: begin
                if (pcm_valid && pcm_ready) begin
                    if (pch) begin
                        pch <= 1'b0;
                        if (paddr == 9'd255) fed <= 1'b1;
                        else paddr <= paddr + 9'd1;
                    end else pch <= 1'b1;
                end
                if (k_valid) begin
                    if (k_ch) begin
                        if (kidx_r >= CAP_OFF && kidx_r < CAP_OFF + N_CAP) begin
                            kmem_r[wp_r[7:0]] <= k_out;
                            wp_r <= wp_r + 9'd1;
                        end
                        kidx_r <= kidx_r + 16'd1;
                    end else begin
                        if (kidx_l >= CAP_OFF && kidx_l < CAP_OFF + N_CAP) begin
                            kmem_l[wp_l[7:0]] <= k_out;
                            wp_l <= wp_l + 9'd1;
                        end
                        kidx_l <= kidx_l + 16'd1;
                    end
                end
                if (feed_done && cap_done) begin
                    st <= 2'd3; cidx <= 11'd0; baud_busy <= 1'b0;
                end
            end
            2'd3: begin
                if (!baud_busy) begin
                    shreg_d    <= {1'b1, ch_data, 1'b0};
                    baud_cnt_d <= 16'd0;
                    bitc_d     <= 4'd0;
                    baud_busy  <= 1'b1;
                    cidx       <= cidx + 11'd1;
                end else if (baud_cnt_d < DBT) begin
                    baud_cnt_d <= baud_cnt_d + 16'd1;
                end else begin
                    baud_cnt_d <= 16'd0;
                    shreg_d    <= {1'b1, shreg_d[9:1]};
                    if (bitc_d == 4'd9) begin
                        baud_busy <= 1'b0;
                        if (cidx == CEND + 11'd1) st <= 2'd0;
                    end else begin
                        bitc_d <= bitc_d + 4'd1;
                    end
                end
            end
            endcase
            tx_r <= (st == 2'd3 && baud_busy) ? shreg_d[0] : 1'b1;
        end
    end

    assign j3_out[0] = pcm_valid;
    assign j3_out[1] = tx_r;
    assign j3_out[2] = (st == 2'd2);
    assign j3_out[3] = pch;
    assign j3_out[4] = pll_lock;
    assign j3_out[5] = (st == 2'd3);
    assign j3_out[6] = k_out[7];
    assign j3_out[7] = 1'b1;

endmodule

`default_nettype wire
