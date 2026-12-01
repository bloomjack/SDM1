// ============================================================================
//  hb_stage — halfband x2 stage, 26-bit samples (Q1.25), stereo (2 banks)
//
//  112.896 MHz version:
//   * the delay line lives in BSRAM circular buffers; the channel is the top
//     address bit, so ONE array per read port serves both banks (no 26-bit
//     channel mux after the RAM: it was 0.5 ns + routing on the critical path);
//   * a pipeline register (s_r2/c_r2) sits between the RAM/ROM output and the
//     multiplier, so the 18x27 multiply reads a fabric register, not the RAM
//     (rev H7e build: BSRAM DO -> 26-bit sum -> DSP was 6.53 ns);
//
//    S_ISS/S_LOAD : read history pair + prefetch coefficient
//    S_SUM        : s_r = hist[j] + hist[L-1-j]        (fabric register)
//    S_PIPE       : s_r2 = s_r                        (multiplier input register)
//    S_MAC        : p_r = c_r2*s_r2 ; acc += p_r ; issue read j+1
//    S_FIN/S_SAT  : acc_f, round/shift/saturate
//    S_OUTE/S_OUTO: two output samples per input
//    SCALE=1      : the fade gain is applied by the stage-0 multiplier
//                   (S_9/S_10/S_11/S_12, same multiplier, same rounding)
//
//  Window after writing the new sample at wpw-1 (per bank!):
//    hist[i] = mem[{ch, (wpw_ch - 1 - i) mod L}]
//  Arithmetic order is unchanged (bit-identical to the FF-based version).
// ============================================================================
`default_nettype none

module hb_stage #(
    parameter integer L  = 100,
    parameter integer AW = 6,
    parameter integer SCALE = 0        // 1 = apply the fade gain here (stage 0)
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
    input  wire signed        [17:0] coef
);
    localparam integer HALF = L / 2;
    localparam integer AWX  = (L > 64) ? 7 : (L > 32) ? 6 : (L > 16) ? 5 : 4;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    // ---- histories: 2 read ports x (2^(AWX+1)) entries, channel = top address bit ----
    // The array is sized to the full {channel, index} address space (2*L <= 2^(AWX+1)):
    // an L-deep-per-bank array with the channel as the top bit would address past the end
    // for channel 1.
    localparam integer MEMN = (2 << AWX);
    reg signed [25:0] mema [0:MEMN-1];
    reg signed [25:0] memb [0:MEMN-1];

    reg [AWX-1:0]     wpw0, wpw1, ji;
    reg [AW-1:0]      j;
    reg [3:0]         st;
    reg               ch_r;
    reg signed [17:0] c_r, c_r2;
    reg signed [26:0] s_r, s_r2;
    reg signed [44:0] p_r;
    reg signed [54:0] acc, acc_f;
    reg               pv;                         // p_r holds a valid product
    reg signed [25:0] ev_sat, odd_r, doa, dob;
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
        for (ii = 0; ii < MEMN; ii = ii + 1) begin
            mema[ii] = 26'sd0; memb[ii] = 26'sd0;
        end
    end

    // ---- write ports (new sample becomes index 0 of the window) ----
    // SCALE=1: the fade gain is applied with the stage-0 multiplier (idle ~92 % of
    // the time). The product was registered in p_r during S_10, so the write path is
    // register -> add/shift/saturate -> BSRAM (no multiplier in the write path).
    reg [AWX-1:0]     wa_d;
    reg               wch_d;
    reg signed [25:0] gs_r;                        // SCALE=1: scaled sample, registered
    wire signed [44:0] gsh   = (p_r + 45'sd65536) >>> 17;
    wire signed [25:0] gsatv = (gsh > 45'sd33554431)  ? SMAX :
                               (gsh < -45'sd33554432) ? SMIN : gsh[25:0];

    always @(posedge clk) begin
        if (in_valid && (st == 4'd0) && !SCALE) begin
            mema[{in_ch, wpw_i}] <= in_data;
            memb[{in_ch, wpw_i}] <= in_data;
        end
        if (SCALE && st == 4'd12) begin
            mema[{wch_d, wa_d}] <= gs_r;
            memb[{wch_d, wa_d}] <= gs_r;
        end
    end

    // ---- two synchronous read ports; the channel is part of the address ----
    always @(posedge clk) begin
        doa <= mema[{ch_r, addrA}];
        dob <= memb[{ch_r, addrB}];
    end

    // ---- MAC datapath ----
    // ONE multiply expression, no operand mux. c_r2/s_r2 are fabric registers in
    // front of the DSP input registers (rev H7e: the RAM/ROM outputs used to feed
    // the DSP through a 26-bit sum and a 26-bit channel mux).
    wire signed [26:0]  ma      = s_r2;
    wire signed [17:0]  mb      = c_r2;
    wire signed [26:0]  xsum    = {{1{doa[25]}}, doa} + {{1{dob[25]}}, dob};
    wire signed [44:0]  p_comb  = mb * ma;
    wire signed [54:0]  p_r_se  = {{10{p_r[44]}}, p_r};
    wire signed [54:0]  acc_n   = pv ? (acc + p_r_se) : acc;
    wire signed [54:0]  shr     = (acc_f + 55'sd65536) >>> 17;
    wire signed [25:0]  satv    = (shr > 55'sd33554431)  ? SMAX :
                                  (shr < -55'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            wpw0 <= {AWX{1'b0}};
            wpw1 <= {AWX{1'b0}};
            ji   <= {AWX{1'b0}};
            j    <= {AW{1'b0}};
            st   <= 4'd0;
            ch_r <= 1'b0;
            acc  <= 55'sd0; pv <= 1'b0;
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
            4'd9: begin                             // SCALE=1: pipeline the gain operands
                s_r2 <= s_r;
                c_r2 <= c_r;
                st   <= 4'd10;
            end
            4'd10: begin                            // SCALE=1: p_r = s_r2 * c_r2
                p_r <= p_comb;
                pv  <= 1'b0;
                st  <= 4'd11;
            end
            4'd11: begin                            // SCALE=1: round/saturate -> gs_r
                gs_r <= gsatv;
                st   <= 4'd12;
            end
            4'd12: st <= 4'd1;                      // gs_r written to the history this cycle
            4'd1: begin                             // fetch coef(0)
                c_r <= coef;
                st  <= 4'd2;
            end
            4'd2: begin                             // load operands: sum of the RAM pair
                s_r  <= xsum;
                c_r2 <= c_r;                        // coefficient for this MAC (prefetched)
                if (j == HALF - 1) odd_r <= doa;
                ji  <= j + {{(AWX-AW){1'b0}}, 1'b1};
                st  <= 4'd3;
            end
            4'd3: begin                             // multiplier input register
                s_r2 <= s_r;
                st   <= 4'd4;
            end
            4'd4: begin                             // multiply result + accumulate
                c_r <= coef;                        // prefetch coef(j+1)
                p_r <= p_comb;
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
