// ============================================================================
//  asrc_hb — halfband x2 stage for the ASRC cascade (26-bit data/coefficients)
//
//  Data: signed 26-bit Q1.25. Coefficients: signed 26-bit Q2.25, folded symmetric
//  ROM (asrc_coef_s.v). One folded MAC computes the even output, the centre tap
//  is the odd output, exactly like hb_stage — but with a 26-bit coefficient and a
//  two-partial-product MAC (a single 27x18 DSP cannot take 26x26):
//
//      s   = h[j] + h[L-1-j]              (27 bit)
//      s_lo= {2'b0, s[8:0]}               (11 bit, zero-extended,  0..511)
//      s_hi= s[26:9]                      (18 bit, signed)
//      c*s = c*s_lo + (c*s_hi << 9)       (exact)
//
//  Three clocks per folded MAC: (0) latch operands, (1) low product, (2) high
//  product + accumulate. One multiplier, no reset on data registers.
//     even = sat26((acc + 2^24) >>> 25),  odd = centre tap
// ============================================================================
`default_nettype none

module asrc_hb #(
    parameter integer L  = 199,          // taps (4k+3)
    parameter integer AW = 8             // coefficient ROM address width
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
    input  wire signed [25:0] coef
);
    localparam integer HALF   = (L - 1) / 2;
    localparam integer CENTRE = HALF;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    reg signed [25:0] hist [0:L-1];
    reg signed [25:0] c_r, sl_r;
    reg signed [17:0] sh_r;
    reg signed [43:0] p_lo;             // c*s_lo (26+11 = 37 used)
    reg signed [57:0] acc;              // 26+27+log2(taps) ~ 55 bit
    reg [AW-1:0]      j;
    reg [1:0]         ph;
    reg [2:0]         st;               // 0 idle, 1 mac loop, 2 out even, 3 out odd
    reg signed [25:0] ev_sat;
    integer k;

    assign in_ready  = (st == 3'd0);
    assign caddr     = j;
    assign out_valid = (st == 3'd2) || (st == 3'd3);
    assign out_data  = (st == 3'd2) ? ev_sat : hist[CENTRE];

    wire signed [26:0]  s     = hist[j] + hist[L - 1 - j];
    wire signed [10:0]  s_lo  = {2'b00, s[8:0]};
    wire signed [17:0]  s_hi  = s[26:9];
    wire signed [43:0]  prod_lo = c_r * sl_r;      // used in ph=1 only
    wire signed [37:0]  prod_hi = c_r * sh_r;      // used in ph=2 only
    wire signed [57:0]  prod_hi_se = {{20{prod_hi[37]}}, prod_hi} <<< 9;
    wire signed [57:0]  acc_n = acc + {{14{p_lo[43]}}, p_lo} + prod_hi_se;
    wire signed [57:0]  shr   = (acc_n + 58'sd16777216) >>> 25;
    wire signed [25:0]  satv  = (shr > 58'sd33554431)  ? SMAX :
                                (shr < -58'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= 3'd0; ph <= 2'd0; j <= {AW{1'b0}};
            acc <= 58'sd0; ev_sat <= 26'sd0;
            c_r <= 26'sd0; sl_r <= 26'sd0; sh_r <= 18'sd0; p_lo <= 44'sd0;
            for (k = 0; k < L; k = k + 1) hist[k] <= 26'sd0;
        end else begin
            case (st)
            3'd0: if (in_valid) begin
                for (k = L-1; k > 0; k = k - 1) hist[k] <= hist[k-1];
                hist[0] <= in_data;
                acc <= 58'sd0;
                j   <= {AW{1'b0}};
                ph  <= 2'd0;
                st  <= 3'd1;
            end
            3'd1: begin
                case (ph)
                2'd0: begin                       // latch operands for MAC j
                    c_r  <= coef;
                    sl_r <= {{15{s_lo[10]}}, s_lo};
                    sh_r <= s_hi;
                    ph   <= 2'd1;
                end
                2'd1: begin                       // low partial product
                    p_lo <= prod_lo;
                    ph   <= 2'd2;
                end
                default: begin                    // high partial product + accumulate
                    ph <= 2'd0;
                    if (j == HALF - 1) begin
                        if (satv > 26'sd33554431)       ev_sat <= SMAX;
                        else if (satv < -26'sd33554432) ev_sat <= SMIN;
                        else                            ev_sat <= satv;
                        st <= 3'd2;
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
