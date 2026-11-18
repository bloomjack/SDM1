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
//  Window after writing the new sample at wpw-1:
//    hist[i] = mem[(wpw - 1 - i) mod L]
//  Arithmetic order is unchanged (bit-identical to the FF-based version).
// ============================================================================
`default_nettype none

module hb_stage #(
    parameter integer L  = 100,
    parameter integer AW = 6
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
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
    localparam         SPR  = (L > 32);          // split multiply (long stage)
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    // ---- histories: 2 banks x 2 read ports, circular ----
    reg signed [25:0] mema0 [0:L-1];
    reg signed [25:0] memb0 [0:L-1];
    reg signed [25:0] mema1 [0:L-1];
    reg signed [25:0] memb1 [0:L-1];

    reg [AWX-1:0]     wpw, ji;
    reg [AW-1:0]      j;
    reg [3:0]         st;
    reg               ch_r;
    reg signed [17:0] c_r;
    reg signed [26:0] s_r;
    reg signed [35:0] pa_r;
    reg signed [36:0] pb_r;
    reg signed [44:0] p_r;
    reg signed [54:0] acc, acc_f;
    reg signed [25:0] ev_sat, odd_r, doa0, doa1, dob0, dob1;
    wire signed [25:0] doa = ch_r ? doa1 : doa0;
    wire signed [25:0] dob = ch_r ? dob1 : dob0;

    assign in_ready  = (st == 4'd0);
    assign caddr     = j;
    assign out_valid = (st == 4'd7) || (st == 4'd8);
    assign out_ch    = ch_r;
    assign out_data  = (st == 4'd7) ? ev_sat : odd_r;

    // ---- circular read addresses for index i1 ----
    wire [AWX-1:0] i1 = (st == 4'd4) ? (j + {{(AWX-AW){1'b0}}, 1'b1})
                                     : {{(AWX-AW){1'b0}}, j};
    wire [AWX:0] tA = {1'b0, wpw} + L - {1'b0, i1} - 1'b1;   // (wpw-1-i1) mod L
    wire [AWX:0] tB = {1'b0, wpw} + {1'b0, i1};              // (wpw+i1) mod L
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
    always @(posedge clk) begin
        if (in_valid && (st == 4'd0)) begin
            if (in_ch) begin
                mema1[wpw] <= in_data;
                memb1[wpw] <= in_data;
            end else begin
                mema0[wpw] <= in_data;
                memb0[wpw] <= in_data;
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
    wire signed [26:0]  xsum   = {{1{doa[25]}}, doa} + {{1{dob[25]}}, dob};
    wire signed [8:0]   c_a = {1'b0, c_r[7:0]};        // 0..255
    wire signed [9:0]   c_b = c_r[17:8];              // -512..511
    wire signed [44:0]  p_split = {{9{pa_r[35]}}, pa_r} +
                                   ({{8{pb_r[36]}}, pb_r} <<< 8);
    wire signed [44:0]  p_comb = SPR ? p_split : (c_r * s_r);
    wire signed [54:0]  p_r_se = {{10{p_r[44]}}, p_r};
    wire signed [54:0]  acc_n  = acc + p_r_se;
    wire signed [54:0]  shr    = (acc_f + 55'sd65536) >>> 17;
    wire signed [25:0]  satv   = (shr > 55'sd33554431)  ? SMAX :
                                 (shr < -55'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            wpw <= {AWX{1'b0}};
            ji  <= {AWX{1'b0}};
            j   <= {AW{1'b0}};
            st  <= 4'd0;
            ch_r <= 1'b0;
            c_r <= 18'sd0; s_r <= 27'sd0; p_r <= 45'sd0;
            pa_r <= 36'sd0; pb_r <= 37'sd0;
            acc <= 55'sd0; acc_f <= 55'sd0;
            ev_sat <= 26'sd0; odd_r <= 26'sd0;
        end else begin
            case (st)
            4'd0: begin
                if (in_valid) begin
                    wpw  <= (wpw == L - 1) ? {AWX{1'b0}} : wpw + 1'b1;
                    ji   <= {AWX{1'b0}};
                    j    <= {AW{1'b0}};
                    ch_r <= in_ch;
                    acc  <= 55'sd0;
                    p_r  <= 45'sd0;
                    st   <= 4'd1;
                end
            end
            4'd1: st <= 4'd2;                       // read for j = 0 is issued here
            4'd2: begin                             // load operands
                s_r <= xsum;
                c_r <= coef;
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
                p_r <= p_comb;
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
