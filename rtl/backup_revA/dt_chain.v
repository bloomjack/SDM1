// ============================================================================
//  dt_chain — stereo PCM -> gain 0.668 -> interp x128 (26-bit) -> 2x SDM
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
//  MS = 10 (final): 5.6448 MHz per channel from 112.896 MHz -> k = 128*fs
//
//  Bit-exact with dt_model_st.py (values/order unchanged by the FIFO).
// ============================================================================
`default_nettype none

module dt_chain #(
    parameter integer MS = 8
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               pcm_valid,
    input  wire               pcm_ch,
    input  wire signed [23:0] pcm,
    output wire               pcm_ready,
    output wire signed [7:0]  k_out,
    output wire               k_valid,
    output wire               k_ch,
    output wire               dbg_iv,
    output wire               dbg_ich,
    output wire signed [28:0] dbg_xint,
    output wire               dbg_v0,
    output wire               dbg_v1
);
    // ---- headroom gain 0.668 (Q1.17), registered product (skid depth 1) ----
    wire signed [25:0] x26 = {pcm, 2'b00};                   // Q1.23 -> Q1.25

    reg  signed [43:0] gpr_r;
    reg                gch;
    reg                gv;
    wire               accept = pcm_valid & ~gv;

    wire signed [43:0] gsh  = (gpr_r + 44'sd65536) >>> 17;
    wire signed [25:0] gsat = (gsh > 44'sd33554431)  ? 26'sd33554431 :
                              (gsh < -44'sd33554432) ? -26'sd33554432 : gsh[25:0];

    // ---- interpolator (channel-tagged, one MAC unit per stage) ----
    wire               i_ready, i_valid, i_ch;
    wire signed [25:0] i_data;
    wire               feed_v = gv & i_ready;

    always @(posedge clk) begin
        if (rst) begin
            gpr_r <= 44'sd0; gch <= 1'b0; gv <= 1'b0;
        end else begin
            if (accept) begin
                gpr_r <= x26 * 18'sd87556;
                gch   <= pcm_ch;
                gv    <= 1'b1;
            end else if (feed_v) begin
                gv <= 1'b0;
            end
        end
    end

    // ---- burst FIFO: interp -> modulator ----
    reg [26:0] fifo [0:255];
    reg [8:0]  wp, rp;
    wire       empty = (wp == rp);
    wire       full  = ((wp - rp) == 9'd256);
    reg [4:0]  tick;
    wire       pop = (tick == 5'd0) && !empty;

    // ---- Q1.25 -> modulator units, two stages ----
    reg signed [25:0] fd_r;
    reg               fch_r, av, av2;
    reg signed [32:0] p63_r;
    wire signed [32:0] psh = (p63_r + 33'sd4) >>> 3;
    wire signed [28:0] xint_c = (psh > 33'sd268435455)  ? 29'sd268435455 :
                                (psh < -33'sd268435456) ? -29'sd268435456 : psh[28:0];

    reg signed [28:0] xq;
    reg               xq_ch, xq_v;

    always @(posedge clk) begin
        if (rst) begin
            wp <= 9'd0;
            rp <= 9'd0;
            tick <= 5'd0;
            fd_r <= 26'sd0; fch_r <= 1'b0; av <= 1'b0; av2 <= 1'b0; p63_r <= 33'sd0;
            xq <= 29'sd0; xq_ch <= 1'b0; xq_v <= 1'b0;
        end else begin
            if (i_valid && !full) begin
                fifo[wp[7:0]] <= {i_ch, i_data};
                wp <= wp + 9'd1;
            end
            if (pop) rp <= rp + 9'd1;

            tick <= (tick == (MS[4:0] - 5'd1)) ? 5'd0 : tick + 5'd1;

            if (pop) begin
                fd_r  <= fifo[rp[7:0]][25:0];
                fch_r <= fifo[rp[7:0]][26];
                av    <= 1'b1;
            end else begin
                av <= 1'b0;
            end
            p63_r <= fd_r * 8'sd63;
            av2   <= av;
            xq    <= xint_c;
            xq_ch <= fch_r;
            xq_v  <= av2;
        end
    end

    interp_cascade interp (
        .clk(clk), .rst(rst),
        .in_valid(feed_v), .in_ch(gch), .in_data(gsat), .in_ready(i_ready),
        .out_valid(i_valid), .out_ch(i_ch), .out_data(i_data), .out_ready(!full)
    );
    assign pcm_ready = ~gv;

    // ---- two modulators ----
    wire signed [7:0] k0, k1;
    wire              v0, v1;

    sdm_core core0 (.clk(clk), .rst(rst), .in_valid(xq_v & ~xq_ch), .x_in(xq),
                    .k_out(k0), .out_valid(v0));
    sdm_core core1 (.clk(clk), .rst(rst), .in_valid(xq_v &  xq_ch), .x_in(xq),
                    .k_out(k1), .out_valid(v1));

    assign k_out   = v1 ? k1 : k0;
    assign k_valid = v0 | v1;
    assign k_ch    = v1;

    assign dbg_iv   = i_valid;
    assign dbg_ich  = i_ch;
    assign dbg_xint = xq;
    assign dbg_v0   = v0;
    assign dbg_v1   = v1;

endmodule

`default_nettype wire
