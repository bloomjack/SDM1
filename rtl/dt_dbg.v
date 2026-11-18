// ============================================================================
//  dt_dbg — stereo hardware bring-up of PCM -> gain -> interp x128 -> SDM
//
//  Each round: reset the chain, feed 256 stereo pairs (L then R) from the test
//  ROMs, capture 256 k-codes per channel starting at CAP_OFF, then dump
//  2*N_CAP hex chars of L followed by 2*N_CAP of R + LF at 1 Mbaud.
//
//  rev D (verifier, 2026-11-16): HDR=1 prepends a 58-hex-char diagnostic header
//   to every dump line:  RR nIL nIR nV0 nV1 nKL nKR hXL hXR hKL hKR  (no spaces)
//   RR  round counter (8b), n* 16-bit event counts, h* 32-bit rotate-xor hashes:
//   nIL/nIR  interpolator outputs per channel      hXL/hXR  hash of xint per channel
//   nV0/nV1  core0/core1 out_valid pulses           hKL/hKR  hash of k per channel (k_valid/k_ch)
//   nKL/nKR  k_valid pulses per k_ch
//   With HDR=1 the dump waits until the chain has drained (32768 k per channel)
//   or a 2^21-cycle timeout after feeding, so counters cover the whole round.
//
//  rev C (verifier, 2026-11-16):
//   FIX-1  `fed` was never cleared -> round 2 deadlocked in st==2 forever
//          (only ONE dump ~31 ms after configuration, then static pins).
//   FIX-2  COOL parameter is used again (was a hard literal 250000, TB defparam had no effect).
//   FIX-3  heartbeat: cool[19] can never be 1 (cool resets at 250000 < 2^19) -> replaced.
//   DIAG=1 (default) maps J3 to clock/reset discriminators, see report table.
// ============================================================================
`default_nettype none

module dt_dbg #(
    parameter integer N_CAP  = 256,
    parameter [15:0]  CAP_OFF = 16'd8192,
    parameter [23:0]  COOL    = 24'd250000,
    parameter integer DIAG    = 0,
    parameter integer HDR     = 1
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

    wire        d_iv, d_ich, d_v0, d_v1;
    wire signed [28:0] d_xint;
    dt_chain chain (
        .clk(clk25), .rst(rst | chain_rst),
        .pcm_valid(pcm_valid), .pcm_ch(pch),
        .pcm(pch ? pcm_rom_r : pcm_rom_l), .pcm_ready(pcm_ready),
        .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(d_iv), .dbg_ich(d_ich), .dbg_xint(d_xint), .dbg_v0(d_v0), .dbg_v1(d_v1)
    );

    // ---- rev D: per-channel counters and hashes over the whole round ----
    reg [7:0]  rnd;
    reg [15:0] nIL, nIR, nV0, nV1, nKL, nKR;
    reg [31:0] hXL, hXR, hKL, hKR;
    reg [20:0] tmo;
    wire [31:0] xe = {{3{d_xint[28]}}, d_xint};
    wire [31:0] ke = {{24{k_out[7]}}, k_out};
    function [31:0] rx; input [31:0] h; input [31:0] v; rx = {h[30:0], h[31]} ^ v; endfunction

    // ---- per-channel capture ----
    reg [15:0] kidx_l, kidx_r;
    reg [8:0]  wp_l, wp_r;
    reg [7:0]  kmem_l [0:255];
    reg [7:0]  kmem_r [0:255];

    wire cap_done = (kidx_l >= (CAP_OFF + N_CAP)) && (kidx_r >= (CAP_OFF + N_CAP));
    wire feed_done = fed;

    // ---- UART dump (1 Mbaud at 25 MHz) ----
    localparam [15:0] DBT  = 16'd24;
    localparam integer HN  = (HDR != 0) ? 58 : 0;  // header nibbles
    localparam [10:0] CEND = 4 * N_CAP + HN;     // header + L payload + R payload
    localparam [15:0] N_OUT = 16'd32768;         // k per channel per round (256 x 128)
    reg [10:0] cidx;
    reg        baud_busy;
    reg [9:0]  shreg_d;
    reg [3:0]  bitc_d;
    reg [15:0] baud_cnt_d;
    reg        tx_r;

    wire [231:0] hdr   = {rnd, nIL, nIR, nV0, nV1, nKL, nKR, hXL, hXR, hKL, hKR};
    wire        in_hdr = (cidx < HN);
    wire [7:0]  hsh    = 8'd57 - cidx[7:0];                  // nibble index from LSB
    wire [3:0]  hnib   = hdr[{hsh, 2'b00} +: 4];
    wire [10:0] cidxp  = in_hdr ? 11'd0 : (cidx - HN);
    wire       second  = (cidxp >= (2 * N_CAP));   // 1 = R half
    wire [10:0] cidx2  = second ? (cidxp - (2 * N_CAP)) : cidxp;
    wire [8:0] ridx    = (cidx2 >= (2 * N_CAP)) ? 9'd0 : cidx2[8:1];
    wire [7:0] membyte = second ? kmem_r[ridx] : kmem_l[ridx];
    wire [3:0] nib     = in_hdr ? hnib : (cidx2[0] ? membyte[3:0] : membyte[7:4]);
    wire [7:0] ch_data = (cidx >= CEND) ? 8'h0A :
                         (nib < 4'd10 ? (8'h30 + {4'b0, nib}) : (8'h37 + {4'b0, nib}));

    reg [23:0] cool;

    always @(posedge clk25) begin
        if (rst) begin
            st <= 2'd0; paddr <= 9'd0; pch <= 1'b0; fed <= 1'b0; chain_rst <= 1'b0;
            kidx_l <= 16'd0; kidx_r <= 16'd0; wp_l <= 9'd0; wp_r <= 9'd0;
            cidx <= 11'd0; baud_busy <= 1'b0; shreg_d <= 10'h3FF; bitc_d <= 4'd0;
            rnd <= 8'd0; nIL <= 16'd0; nIR <= 16'd0; nV0 <= 16'd0; nV1 <= 16'd0; nKL <= 16'd0; nKR <= 16'd0;
            hXL <= 32'd0; hXR <= 32'd0; hKL <= 32'd0; hKR <= 32'd0; tmo <= 21'd0;
            baud_cnt_d <= 16'd0; tx_r <= 1'b1; cool <= 24'd0;
        end else begin
            chain_rst <= 1'b0;
            if (d_iv) begin
                if (d_ich) begin nIR <= nIR + 16'd1; hXR <= rx(hXR, xe); end
                else       begin nIL <= nIL + 16'd1; hXL <= rx(hXL, xe); end
            end
            if (d_v0) nV0 <= nV0 + 16'd1;
            if (d_v1) nV1 <= nV1 + 16'd1;
            if (k_valid) begin
                if (k_ch) begin nKR <= nKR + 16'd1; hKR <= rx(hKR, ke); end
                else      begin nKL <= nKL + 16'd1; hKL <= rx(hKL, ke); end
            end
            case (st)
            2'd0: begin
                if (cool == COOL) begin               // 10 ms at COOL=250000
                    st <= 2'd1; chain_rst <= 1'b1; cool <= 24'd0;
                    fed <= 1'b0;                      // FIX-1: re-arm feeding for the next round
                    nIL <= 16'd0; nIR <= 16'd0; nV0 <= 16'd0; nV1 <= 16'd0; nKL <= 16'd0; nKR <= 16'd0;
                    hXL <= 32'd0; hXR <= 32'd0; hKL <= 32'd0; hKR <= 32'd0; tmo <= 21'd0;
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
                if (fed && !(&tmo)) tmo <= tmo + 21'd1;
                if (feed_done && cap_done &&
                    (HDR == 0 || (kidx_l >= N_OUT && kidx_r >= N_OUT) || (&tmo))) begin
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
                        if (cidx == CEND + 11'd1) begin st <= 2'd0; rnd <= rnd + 8'd1; end
                    end else begin
                        bitc_d <= bitc_d + 4'd1;
                    end
                end
            end
            endcase
            tx_r <= (st == 2'd3 && baud_busy) ? shreg_d[0] : 1'b1;
        end
    end

    // ---- diagnostics (FIX-3 + clock/reset discriminators) ----
    // free-running, NOT reset: prove that a clock reaches fabric FFs at all
    reg [7:0]  div25;            // clk25 / 2^4 on div25[3] = 1.5625 MHz
    reg [7:0]  div50;            // clk   / 2^6 on div50[5] = 781.25 kHz (raw 50 MHz input)
    // reset by rst: proves that rst is released
    reg [21:0] hb;               // hb[20]: toggles every 2^20/25e6 = 41.9 ms
    initial begin div25 = 8'd0; div50 = 8'd0; end          // sim only; Gowin power-up = 0
    always @(posedge clk25) div25 <= div25 + 8'd1;
    always @(posedge clk)   div50 <= div50 + 8'd1;
    always @(posedge clk25) if (rst) hb <= 22'd0; else hb <= hb + 22'd1;

    generate if (DIAG != 0) begin : g_diag
        assign j3_out[0] = div25[3];      // J3.1: 1.5625 MHz  -> clk25 alive
        assign j3_out[1] = tx_r;          // J3.2: UART 1 Mbaud
        assign j3_out[2] = (st == 2'd2);  // J3.3: feeding
        assign j3_out[3] = div50[5];      // J3.4: 781.25 kHz  -> 50 MHz input alive
        assign j3_out[4] = pll_lock;      // J3.5: PLL LOCK (async)
        assign j3_out[5] = (st == 2'd3);  // J3.6: dumping
        assign j3_out[6] = rst;           // J3.7: reset level (must be 0)
        assign j3_out[7] = hb[20];        // J3.8: 11.9 Hz heartbeat in reset domain
    end else begin : g_func
        assign j3_out[0] = pcm_valid;
        assign j3_out[1] = tx_r;
        assign j3_out[2] = (st == 2'd2);
        assign j3_out[3] = pch;
        assign j3_out[4] = pll_lock;
        assign j3_out[5] = (st == 2'd3);
        assign j3_out[6] = k_out[7];
        assign j3_out[7] = 1'b1;
    end endgenerate

endmodule

`default_nettype wire
