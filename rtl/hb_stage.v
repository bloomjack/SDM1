// ============================================================================
//  hb_stage — halfband x2 stage, 26-bit samples (Q1.25), stereo (2 banks)
//
//  112.896 MHz version:
//   * the delay line lives in BSRAM circular buffers (2 banks x 2 read ports);
//     the read is issued during the MAC phase, data is ready in the load phase;
//   * the long stage (L > 32) splits the 18x27 multiply into two 9x27 partial
//     products over two cycles, so no wide LUT multiply sits in one clock.
//
//    S_ISS  : issue read for j = 0
//    S_LOAD : s_r = hist[j] + hist[L-1-j], c_r = coef(j)
//    S_MUL  : (long stage) plo = c_lo*s_r, phi = c_hi*s_r
//    S_MAC  : p_r = c_r*s_r  (or plo + (phi<<9)); acc += p_r ; issue read j+1
//    S_FIN  : acc_f = acc + p_r
//    S_SAT  : round/shift/saturate
//    S_OUTE/S_OUTO : two output samples per input
//
//  Window after writing the new sample at wpw-1 (per bank!):
//    hist[i] = mem_ch[(wpw_ch - 1 - i) mod L]
//  rev C (verifier, 2026-11-18), DSP-friendly datapath, same cycle count:
//   * p_r is a pure product register (no constant load in S_IDLE): the first
//     term is masked with pv instead, so p_r can be absorbed as the DSP output
//     register; s_r/c_r are plain CE registers (DSP input registers);
//   * the split multiply (SPR) is disabled: 18x27 fits one MULTALU27X18 once the
//     DSP registers are used (saves one DSP and one cycle per MAC in stage 0);
//   * no reset on pure datapath registers (s_r, c_r, p_r, acc_f, ev_sat, odd_r).
//  rev B (verifier, 2026-11-18): ONE write pointer per history bank (wpw0/wpw1).
//  rev A shared a single wpw between both banks, so in stereo every bank was
//  written at every second address and the window read stale entries (T5 FAIL,
//  T3/T4 PASS because they only use bank 0).
//  Arithmetic order is unchanged (bit-identical to the FF-based version).
// ============================================================================
`default_nettype none

module hb_stage #(
    parameter integer L  = 100,
    parameter integer AW = 6,
    parameter integer SCALE = 0        // 1 = apply the fade gain here (stage 0), frees 1 DSP
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
    input  wire signed [17:0] gain,    // Q1.17 fade coefficient, used only when SCALE=1
    output wire               in_ready,
    output wire               out_valid,
    output wire               out_ch,
    output wire signed [25:0] out_data,
    input  wire               out_ready,
    output wire [AW-1:0]      caddr,
    input  wire signed [17:0] coef
);
    localparam integer HALF = L / 2;
    localparam integer AWX  = (L > 64) ? 7 : (L > 32) ? 6 : (L > 16) ? 5 : 4;
    localparam         SPR  = 0;                 // rev C: no split, one 18x27 DSP per stage
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    // ---- histories: 2 banks x 2 read ports, circular ----
    reg signed [25:0] mema0 [0:L-1];
    reg signed [25:0] memb0 [0:L-1];
    reg signed [25:0] mema1 [0:L-1];
    reg signed [25:0] memb1 [0:L-1];

    reg [AWX-1:0]     wpw0, wpw1, ji;
    reg [AW-1:0]      j;
    reg [3:0]         st;
    reg               ch_r;
    reg signed [17:0] c_r;
    reg signed [26:0] s_r;
    reg signed [35:0] pa_r;
    reg signed [36:0] pb_r;
    reg signed [44:0] p_r;
    reg signed [54:0] acc, acc_f;
    reg               pv;                         // p_r holds a valid product
    reg signed [25:0] ev_sat, odd_r, doa0, doa1, dob0, dob1;
    wire signed [25:0] doa = ch_r ? doa1 : doa0;
    wire signed [25:0] dob = ch_r ? dob1 : dob0;
    wire [AWX-1:0]    wpw   = ch_r  ? wpw1 : wpw0;   // pointer of the sample in flight (reads)
    wire [AWX-1:0]    wpw_i = in_ch ? wpw1 : wpw0;   // pointer of the incoming sample (write)

    assign in_ready  = (st == 4'd0);
    assign caddr     = (st == 4'd4) ? (j + {{(AW-1){1'b0}}, 1'b1}) : j;   // prefetch coef(j+1) in MAC
    assign out_valid = (st == 4'd7) || (st == 4'd8);
    assign out_ch    = ch_r;
    assign out_data  = (st == 4'd7) ? ev_sat : odd_r;

    // ---- circular read addresses for index i1 ----
    wire [AWX:0] tA = {1'b0, wpw} + L - {1'b0, ji} - 1'b1;   // (wpw-1-ji) mod L
    wire [AWX:0] tB = {1'b0, wpw} + {1'b0, ji};              // (wpw+ji) mod L
    wire [AWX-1:0] addrA = (tA >= L) ? (tA - L) : tA[AWX-1:0];
    wire [AWX-1:0] addrB = (tB >= L) ? (tB - L) : tB[AWX-1:0];

    // BSRAM power-up state (hardware is 0; this keeps simulation deterministic)
    integer ii;
    initial begin
        for (ii = 0; ii < L; ii = ii + 1) begin
            mema0[ii] = 26'sd0; memb0[ii] = 26'sd0;
            mema1[ii] = 26'sd0; memb1[ii] = 26'sd0;
        end
    end

    // ---- write port (new sample becomes index 0 of the window) ----
    // SCALE=1: the fade gain is applied here with the stage-0 multiplier (idle ~92 % of
    // the time), which removes the dedicated gain DSP from dt_chain. Arithmetic is the
    // same as before: (x26 * gain + 65536) >>> 17, saturated to 26 bit.
    reg [AWX-1:0]     wa_d;
    reg               wch_d;
    reg signed [25:0] gs_r;                        // SCALE=1: scaled sample, registered
    // SCALE=1: the product was registered in p_r during S_9, so this path is
    // register -> add/shift/saturate -> BSRAM (no multiplier in the write path).
    wire signed [44:0] gsh   = (p_r + 45'sd65536) >>> 17;
    wire signed [25:0] gsatv = (gsh > 45'sd33554431)  ? SMAX :
                               (gsh < -45'sd33554432) ? SMIN : gsh[25:0];

    always @(posedge clk) begin
        if (in_valid && (st == 4'd0) && !SCALE) begin
            if (in_ch) begin
                mema1[wpw_i] <= in_data;
                memb1[wpw_i] <= in_data;
            end else begin
                mema0[wpw_i] <= in_data;
                memb0[wpw_i] <= in_data;
            end
        end
        // rev H7b (verifier): gated by SCALE. Without it the synthesizer cannot prove that
        // st never reaches 10 in SCALE=0 stages and keeps a second write source in ALL seven
        // stages: DSP output -> round/saturate -> BSRAM DI (H7a worst path: s3, 8.87 ns).
        // The value is registered (gs_r, S_10) and written in S_11: register -> BSRAM.
        if (SCALE && st == 4'd11) begin
            if (wch_d) begin
                mema1[wa_d] <= gs_r;
                memb1[wa_d] <= gs_r;
            end else begin
                mema0[wa_d] <= gs_r;
                memb0[wa_d] <= gs_r;
            end
        end
    end

    // ---- two synchronous read ports (one RAM per array) ----
    always @(posedge clk) begin
        doa0 <= mema0[addrA];
        doa1 <= mema1[addrA];
        dob0 <= memb0[addrB];
        dob1 <= memb1[addrB];
    end

    // ---- MAC datapath ----
    // ONE multiply expression, no operand mux (rev H7a, verifier 2026-11-21):
    // SCALE=1 latches the sample and the gain into s_r/c_r IN THE ACCEPT CYCLE (st 0),
    // and S_9 multiplies s_r*c_r like any MAC step. rev H7 read in_data/gain in S_9,
    // one clock after the handshake: dac_top switches feed_pcm to R right after L is
    // accepted (pend_l clears), so the L history was written with R's sample (both
    // channels = R). The tb (T5) held pcm stable after valid and could not see it.
    wire signed [26:0]  ma      = s_r;
    wire signed [17:0]  mb      = c_r;
    wire signed [26:0]  xsum   = {{1{doa[25]}}, doa} + {{1{dob[25]}}, dob};
    wire signed [8:0]   c_a = {1'b0, c_r[7:0]};        // 0..255
    wire signed [9:0]   c_b = c_r[17:8];              // -512..511
    wire signed [44:0]  p_split = {{9{pa_r[35]}}, pa_r} +
                                   ({{8{pb_r[36]}}, pb_r} <<< 8);
    wire signed [44:0]  p_comb = SPR ? p_split : (mb * ma);
    wire signed [54:0]  p_r_se = {{10{p_r[44]}}, p_r};
    wire signed [54:0]  acc_n  = pv ? (acc + p_r_se) : acc;
    wire signed [54:0]  shr    = (acc_f + 55'sd65536) >>> 17;
    wire signed [25:0]  satv   = (shr > 55'sd33554431)  ? SMAX :
                                 (shr < -55'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            wpw0 <= {AWX{1'b0}};
            wpw1 <= {AWX{1'b0}};
            ji  <= {AWX{1'b0}};
            j   <= {AW{1'b0}};
            st  <= 4'd0;
            ch_r <= 1'b0;
            acc <= 55'sd0; pv <= 1'b0;
        end else begin
            case (st)
            4'd0: begin
                if (in_valid) begin
                    if (in_ch) wpw1 <= (wpw1 == L - 1) ? {AWX{1'b0}} : wpw1 + 1'b1;
                    else       wpw0 <= (wpw0 == L - 1) ? {AWX{1'b0}} : wpw0 + 1'b1;
                    ji   <= {AWX{1'b0}};
                    j    <= {AW{1'b0}};
                    ch_r <= in_ch;
                    acc  <= 55'sd0;
                    pv   <= 1'b0;
                    if (SCALE) begin
                        wa_d  <= wpw_i;          // write address of the incoming sample
                        wch_d <= in_ch;
                        s_r   <= {in_data[25], in_data};   // latch NOW (handshake cycle)
                        c_r   <= gain;                      // gain of this sample
                        st    <= 4'd9;           // gain multiply first (same DSP)
                    end else begin
                        st <= 4'd1;
                    end
                end
            end
            4'd9: begin                             // SCALE=1: p_r = s_r * c_r (sample x gain)
                p_r <= p_comb;                      // through the shared multiplier
                pv  <= 1'b0;
                st  <= 4'd10;
            end
            4'd10: begin                            // SCALE=1: round/saturate -> gs_r
                gs_r <= gsatv;
                st   <= 4'd11;
            end
            4'd11: st <= 4'd1;                      // gs_r written to the history this cycle
            4'd1: begin                             // read for j = 0 issued; fetch coef(0)
                c_r <= coef;
                st  <= 4'd2;
            end
            4'd2: begin                             // load operands (c_r is prefetched)
                s_r <= xsum;
                if (j == HALF - 1) odd_r <= doa;
                ji  <= j + {{(AWX-AW){1'b0}}, 1'b1};
                st  <= SPR ? 4'd3 : 4'd4;
            end
            4'd3: begin                             // split multiply: low/high chunks
                pa_r <= c_a * s_r;
                pb_r <= c_b * s_r;
                st   <= 4'd4;
            end
            4'd4: begin                             // multiply result + accumulate
                c_r <= coef;                        // prefetch coef(j+1)
                p_r <= p_comb;                      // pure DSP product register
                pv  <= 1'b1;
                acc <= acc_n;
                if (j == HALF - 1) begin
                    st <= 4'd5;
                end else begin
                    j   <= j + {{(AW-1){1'b0}}, 1'b1};
                    ji  <= j + {{(AWX-AW){1'b0}}, 2'd2};
                    st  <= 4'd2;
                end
            end
            4'd5: begin
                acc_f <= acc_n;
                st    <= 4'd6;
            end
            4'd6: begin
                ev_sat <= satv;
                st     <= 4'd7;
            end
            4'd7: if (out_ready) st <= 4'd8;
            4'd8: if (out_ready) st <= 4'd0;
            default: st <= 4'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
