// ============================================================================
//  dt_chain — stereo PCM -> gain 0.668 -> interp x128 (26-bit) -> 2x SDM
//
//  PCM input is channel-tagged (pcm_ch) and accepted one sample at a time with
//  pcm_ready. The gain, the interpolator (one shared MAC) and the output scaling
//  are shared between channels; only the SDM cores are per-channel.
//  Output is channel-tagged (k_ch) with k_valid pulses.
//
//  Bit-exact with dt_model_st.py (FSMP = 25).
// ============================================================================
`default_nettype none

module dt_chain (
    input  wire               clk,
    input  wire               rst,
    input  wire               pcm_valid,
    input  wire               pcm_ch,
    input  wire signed [23:0] pcm,
    output wire               pcm_ready,
    output wire signed [7:0]  k_out,
    output wire               k_valid,
    output wire               k_ch
);
    // ---- headroom gain 0.668 (Q1.17) ----
    wire signed [25:0] x26  = {pcm, 2'b00};                   // Q1.23 -> Q1.25
    wire signed [43:0] gpr  = x26 * 18'sd87556;
    wire signed [43:0] gsh  = (gpr + 44'sd65536) >>> 17;
    wire signed [25:0] gsat = (gsh > 44'sd33554431)  ? 26'sd33554431 :
                              (gsh < -44'sd33554432) ? -26'sd33554432 : gsh[25:0];

    // ---- interpolator (channel-tagged, shared) ----
    wire               i_ready, i_valid, i_ch;
    wire signed [25:0] i_data;
    interp_cascade interp (
        .clk(clk), .rst(rst),
        .in_valid(pcm_valid), .in_ch(pcm_ch), .in_data(gsat), .in_ready(i_ready),
        .out_valid(i_valid), .out_ch(i_ch), .out_data(i_data), .out_ready(1'b1)
    );
    assign pcm_ready = i_ready;

    // ---- Q1.25 -> modulator units ----
    wire signed [32:0] p63  = i_data * 8'sd63;
    wire signed [32:0] psh  = (p63 + 33'sd4) >>> 3;
    wire signed [28:0] xint = (psh > 33'sd268435455)  ? 29'sd268435455 :
                              (psh < -33'sd268435456) ? -29'sd268435456 : psh[28:0];

    // ---- two modulators ----
    wire signed [7:0] k0, k1;
    wire              v0, v1;

    sdm_core core0 (.clk(clk), .rst(rst), .in_valid(i_valid & ~i_ch), .x_in(xint),
                    .k_out(k0), .out_valid(v0));
    sdm_core core1 (.clk(clk), .rst(rst), .in_valid(i_valid &  i_ch), .x_in(xint),
                    .k_out(k1), .out_valid(v1));

    // channel tag delayed exactly like the core's 1-cycle out_valid
    reg iv_d, ich_d;
    always @(posedge clk) begin
        iv_d  <= i_valid;
        ich_d <= i_ch;
    end

    assign k_out   = ich_d ? k1 : k0;
    assign k_valid = iv_d;
    assign k_ch    = ich_d;

endmodule

`default_nettype wire
