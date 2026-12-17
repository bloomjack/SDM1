// ============================================================================
//  pcm_sdm_chain — stereo PCM -> gain 0.805 -> interp x128 (26-bit) -> 2x SDM
//
//  The interpolator produces 128 samples per PCM in a burst; a 256-entry FIFO
//  decouples that burst from the modulator, which is fed from a strict MS-clock
//  grid. This keeps the k-stream sample instants evenly spaced (no pitch jitter)
//  while the average rate is 128*fs.
//
//  Pipelined for 112.896 MHz: the input gain is a registered skid stage and the
//  FIFO -> modulator scaling takes two clocks. The k-stream is emitted by the
//  modulators' own out_valid (the cores are 6-step pipelines).
//
//  MS = 10 (final): grid 11.2896 MHz alternating L/R -> 5.6448 MHz = 128*fs per
//  channel, one sample per core every 20 clocks (core needs 9, CIC up to 18).
//  rev B (verifier, 2026-11-18): per-channel FIFOs + strict L/R slot alternation.
//
//  Bit-exact with dt_model_st.py (values/order unchanged by the FIFO).
// ============================================================================
`default_nettype none

module pcm_sdm_chain #(
    parameter integer MS_DIV = 8
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               pcm_valid,
    input  wire               pcm_ch,
    input  wire signed [23:0] pcm,
    input  wire        [17:0] gain,          // Q1.17 fade coefficient (nominal 105513 = 0.805, fade_muten GAIN_NOM)
    output wire               pcm_ready,
    output wire signed [7:0]  k_out,
    output wire               k_valid,
    output wire               k_ch,
    output wire               dbg_iv,
    output wire               dbg_ich,
    output wire signed [28:0] dbg_xint,
    output wire               dbg_v0,
    output wire               dbg_v1,
    output wire signed [25:0] dbg_idata,
    output wire               dbg_empty,
    output wire               dbg_afull,
    output reg                ovf,           // kept 0: the valid/ready handshake cannot lose a write
    output wire               sdm_sat        // OR of both modulators' clamp pulses
);
    // ---- headroom gain 0.805 (Q1.17) is now applied by interp stage 0 (SCALE=1),
    // which frees the dedicated 26x18 multiplier (DSP 28 -> 27). Same arithmetic:
    // (x26 * gain + 65536) >>> 17, saturated, done in hb_stage before the MAC loop.
    wire signed [25:0] x26 = {pcm, 2'b00};                   // Q1.23 -> Q1.25

    // ---- interpolator (channel-tagged, one MAC unit per stage) ----
    // No skid stage any more: stage 0 applies the gain and needs in_valid for one cycle,
    // so pcm_ready is simply the cascade's in_ready (the feeder holds pend until then).
    wire               i_ready, i_valid, i_ch;
    wire signed [25:0] i_data;

    // ---- per-channel burst FIFOs: interp -> modulator (rev B) ----
    // The interpolator emits 128 samples of ONE channel in a burst. rev A used a
    // single FIFO, so one core received samples every MS clocks (sdm_core needs 9,
    // a CIC needs up to 18) -> silent drops at MS<9 and in the CIC.
    // rev B: one FIFO per channel; the MS grid alternates L, R, L, R ... so each
    // core (and each downstream CIC) sees exactly one sample per 2*MS clocks.
    // Per-channel values and order are unchanged -> still bit-exact.
    reg [25:0] fifo_l [0:255];
    reg [25:0] fifo_r [0:255];
    reg [8:0]  wp_l, rp_l, wp_r, rp_r;
    wire       empty_l = (wp_l == rp_l);
    wire       empty_r = (wp_r == rp_r);
    wire       full_l  = ((wp_l - rp_l) == 9'd256);
    wire       full_r  = ((wp_r - rp_r) == 9'd256);
    // rev G (timing): registered almost-full, threshold 248 of 256. One write per clock max
    // and 1-clk flag latency -> overflow impossible; measured max fill is 71, so no
    // functional change. Removes the subtract+compare from the CE / out_ready path.
    reg        afull_l, afull_r;
    always @(posedge clk) begin
        if (rst) begin afull_l <= 1'b0; afull_r <= 1'b0; end
        else begin
            afull_l <= ((wp_l - rp_l) >= 9'd248);
            afull_r <= ((wp_r - rp_r) >= 9'd248);
        end
    end
    wire       i_full  = i_ch ? afull_r : afull_l;    // back-pressure for the channel on the bus
    reg [4:0]  tick;
    reg        slot;                                  // 0 = L slot, 1 = R slot
    wire       grid = (tick == 5'd0);
    wire       pop_l = grid && !slot && !empty_l;
    wire       pop_r = grid &&  slot && !empty_r;
    wire       pop   = pop_l | pop_r;

    // ---- Q1.25 -> modulator units, two stages ----
    reg signed [25:0] fd_r;
    reg               fch_r, av, av2;
    reg signed [32:0] p63_r;
    wire signed [32:0] fd_se = {{7{fd_r[25]}}, fd_r};   // 26 -> 33 bit, x63 without losing MSBs
    wire signed [32:0] psh = (p63_r + 33'sd4) >>> 3;
    wire signed [28:0] xint_c = (psh > 33'sd268435455)  ? 29'sd268435455 :
                                (psh < -33'sd268435456) ? -29'sd268435456 : psh[28:0];

    reg signed [28:0] xq;
    reg               xq_ch, xq_v;

    always @(posedge clk) begin
        if (rst) begin
            wp_l <= 9'd0; rp_l <= 9'd0; wp_r <= 9'd0; rp_r <= 9'd0;
            tick <= 5'd0; slot <= 1'b0;
            fd_r <= 26'sd0; fch_r <= 1'b0; av <= 1'b0; av2 <= 1'b0; p63_r <= 33'sd0;
            xq <= 29'sd0; xq_ch <= 1'b0; xq_v <= 1'b0; ovf <= 1'b0;
        end else begin
            // No lost write is possible: the interpolator's out_ready is !i_full, so
            // valid+full is ordinary backpressure and the producer holds the sample.
            // (Verifier V-13: the old ovf<=1 here fired on backpressure and killed audio.)
            ovf <= 1'b0;
            if (i_valid && !i_full) begin
                if (i_ch) begin fifo_r[wp_r[7:0]] <= i_data; wp_r <= wp_r + 9'd1; end
                else      begin fifo_l[wp_l[7:0]] <= i_data; wp_l <= wp_l + 9'd1; end
            end
            if (pop_l) rp_l <= rp_l + 9'd1;
            if (pop_r) rp_r <= rp_r + 9'd1;

            tick <= (tick == (MS_DIV[4:0] - 5'd1)) ? 5'd0 : tick + 5'd1;
            if (grid) slot <= ~slot;                  // strict L/R alternation of grid slots

            if (pop) begin
                fd_r  <= pop_r ? fifo_r[rp_r[7:0]] : fifo_l[rp_l[7:0]];
                fch_r <= pop_r;
                av    <= 1'b1;
            end else begin
                av <= 1'b0;
            end
            p63_r <= (fd_se <<< 6) - fd_se;    // exactly x63 in 33 bits (64x - x); verified by T5
            av2   <= av;
            xq    <= xint_c;
            xq_ch <= fch_r;
            xq_v  <= av2;
        end
    end

    interp_cascade interp (
        .clk(clk), .rst(rst),
        .in_valid(pcm_valid), .in_ch(pcm_ch), .in_data(x26), .gain(gain), .in_ready(i_ready),
        .out_valid(i_valid), .out_ch(i_ch), .out_data(i_data), .out_ready(!i_full)
    );
    assign pcm_ready = i_ready;

    // ---- two modulators ----
    wire signed [7:0] k0, k1;
    wire              v0, v1, ovl0, ovl1;

    assign sdm_sat = ovl0 | ovl1;

    sdm_core core0 (.clk(clk), .rst(rst), .in_valid(xq_v & ~xq_ch), .x_in(xq),
                    .k_out(k0), .out_valid(v0), .ovl(ovl0));
    sdm_core core1 (.clk(clk), .rst(rst), .in_valid(xq_v &  xq_ch), .x_in(xq),
                    .k_out(k1), .out_valid(v1), .ovl(ovl1));

    assign k_out   = v1 ? k1 : k0;
    assign k_valid = v0 | v1;
    assign k_ch    = v1;

    assign dbg_iv   = i_valid;
    assign dbg_ich  = i_ch;
    assign dbg_xint = xq;
    assign dbg_v0    = v0;
    assign dbg_v1    = v1;
    assign dbg_idata = i_data;
    assign dbg_empty = empty_l | empty_r;
    assign dbg_afull = afull_l | afull_r;

endmodule

`default_nettype wire
