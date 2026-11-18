// ============================================================================
//  asrc_hb — halfband x2 interpolator stage for the ASRC cascade   (rev B)
//
//  Polyphase form, same structure as the main-chain hb_stage:
//    * the ROM holds ONLY the K non-zero side taps of the halfband (addr 0 = farthest
//      from the centre, addr K-1 = next to it), 27-bit signed, scale 2^27 of h, i.e.
//      Q1.26 of the polyphase coefficient 2h (sum = 1.0);
//    * the history is 2K input samples (L = 2K), newest first;
//    * even (mid-point) output = sum_j c[j]*(hist[j] + hist[L-1-j]), j = 0..K-1,
//      rounded >>> 26  -> gain 1.0;
//    * odd output  = hist[K-1]  (the centre-tap phase, gain 1.0 = 2 x 0.5);
//    * order of the two outputs per input: even (older, mid-point) then odd.
//
//  MAC: 27-bit coefficient x 27-bit folded sum, two partial products on a 27x18 DSP:
//      s    = hist[j] + hist[L-1-j]          (27 bit)
//      s_lo = {9'b0, s[8:0]}                 (unsigned, 0..511 -> 18-bit port)
//      s_hi = s[26:9]                        (18 bit signed)
//      c*s  = c*s_lo + (c*s_hi << 9)         (exact)
//
//  rev B (verifier, 2026-11-19), vs rev A:
//   * rev A used a ROM WITH the zero taps (scale h, one-side sum 0.25) and L = full
//     tap count: the even output was centred on the SAME input sample as the odd one
//     and had gain 0.5 -> image at fs_in -9.5 dBc (1 kHz) ... +1.9 dBc (19 kHz).
//     It was bit-exact with asrc_model.py only because the model had the same error;
//   * coefficient 26 -> 27 bit (scale 2^27), shift 25 -> 26;
//   * low-part operand register is 18 bit (rev A: 26 bit -> a 26x26 multiplier that
//     cannot map onto one MULTALU27X18).
// ============================================================================
`default_nettype none

module asrc_hb #(
    parameter integer L  = 100,          // history length = 2 x non-zero side taps
    parameter integer AW = 6             // coefficient ROM address width (>= log2(L/2))
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    output wire               in_ready,
    output wire               out_valid,
    output wire signed [25:0] out_data,
    input  wire               out_ready,
    output wire [AW-1:0]      caddr,
    input  wire signed [26:0] coef
);
    localparam integer K      = L / 2;
    localparam integer CENTRE = K - 1;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    reg signed [25:0] hist [0:L-1];
    reg signed [26:0] c_r;
    reg signed [17:0] sl_r, sh_r;
    reg signed [44:0] p_lo;             // 27 x 18 (low part < 2^9)  -> 37 bit used
    reg signed [63:0] acc;              // 27 + 27 + log2(K) + 9 headroom
    reg [AW-1:0]      j;
    reg [1:0]         ph;
    reg [2:0]         st;               // 0 idle, 1 mac loop, 2 out even, 3 out odd
    reg signed [25:0] ev_sat;
    integer k;

    assign in_ready  = (st == 3'd0);
    assign caddr     = j;
    assign out_valid = (st == 3'd2) || (st == 3'd3);
    assign out_data  = (st == 3'd2) ? ev_sat : hist[CENTRE];

    wire signed [26:0]  s       = hist[j] + hist[L - 1 - j];
    wire signed [17:0]  s_lo    = {9'b0, s[8:0]};
    wire signed [17:0]  s_hi    = s[26:9];
    wire signed [44:0]  prod_lo = c_r * sl_r;
    wire signed [44:0]  prod_hi = c_r * sh_r;
    wire signed [63:0]  acc_n   = acc + p_lo + ($signed({{19{prod_hi[44]}}, prod_hi}) <<< 9);
    wire signed [63:0]  shr     = (acc_n + 64'sd33554432) >>> 26;
    wire signed [25:0]  satv    = (shr > 64'sd33554431)  ? SMAX :
                                  (shr < -64'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= 3'd0; ph <= 2'd0; j <= {AW{1'b0}};
            acc <= 64'sd0; ev_sat <= 26'sd0;
            c_r <= 27'sd0; sl_r <= 18'sd0; sh_r <= 18'sd0; p_lo <= 45'sd0;
            for (k = 0; k < L; k = k + 1) hist[k] <= 26'sd0;
        end else begin
            case (st)
            3'd0: if (in_valid) begin
                for (k = L-1; k > 0; k = k - 1) hist[k] <= hist[k-1];
                hist[0] <= in_data;
                acc <= 64'sd0;
                j   <= {AW{1'b0}};
                ph  <= 2'd0;
                st  <= 3'd1;
            end
            3'd1: begin
                case (ph)
                2'd0: begin                       // latch operands for MAC j
                    c_r  <= coef;
                    sl_r <= s_lo;
                    sh_r <= s_hi;
                    ph   <= 2'd1;
                end
                2'd1: begin                       // low partial product
                    p_lo <= prod_lo;
                    ph   <= 2'd2;
                end
                default: begin                    // high partial product + accumulate
                    ph <= 2'd0;
                    if (j == K - 1) begin
                        ev_sat <= satv;
                        st     <= 3'd2;
                    end else begin
                        acc <= acc_n;
                        j   <= j + {{(AW-1){1'b0}}, 1'b1};
                    end
                end
                endcase
            end
            3'd2: if (out_ready) st <= 3'd3;
            3'd3: if (out_ready) st <= 3'd0;
            default: st <= 3'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
