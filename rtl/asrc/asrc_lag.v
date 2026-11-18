// ============================================================================
//  asrc_lag — 6-point 5th-order Lagrange (Farrow form) fractional delay
//
//  y = sum_m mu^m * F_m ,  F_m = sum_k f[m][k]*d[k]
//  f[m][k] are the exact Lagrange basis coefficients in Q2.22 (asrc_lag_coef.v).
//  Arithmetic identical to asrc_model.lagrange():
//      F_m = (sum f*d + 2^21) >> 22 (rounded),  r = F5,
//      r   = ((r*mu) >> 24) + F_m  for m = 4..0
//  Functional load-and-go interface for verification.
// ============================================================================
`default_nettype none

module asrc_lag (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    input  wire signed [25:0] d0, d1, d2, d3, d4, d5,
    input  wire        [23:0] mu,
    output reg  signed [25:0] y,
    output reg                done
);
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    reg signed [25:0] dx [0:5];
    reg signed [23:0] mu_r;
    wire signed [25:0] cd;

    reg signed [53:0] facc;              // exact accumulator (54 bit)
    reg signed [25:0] Fm [0:5];
    reg signed [53:0] r;
    reg [2:0]         m, k;
    reg [1:0]         st;                // 0 idle, 1 Fm, 2 horner
    integer i;

    wire [5:0]         ca   = ({3'd0, m} * 6'd6) + {3'd0, k};   // m*6 + k, 6-bit
    wire signed [25:0] dsel = dx[k];
    wire signed [53:0] fmacc = facc + cd * dsel;
    wire signed [53:0] fmout = (fmacc + 54'sd2097152) >>> 22;   // incl. the k=5 term
    wire signed [77:0] hacc  = r * mu_r;                 // exact product
    wire signed [53:0] hval  = (hacc >>> 24) + Fm[m];
    asrc_lag_coef rom(.addr(ca), .data(cd));

    wire signed [25:0] ysat  = (hval > 54'sd33554431)  ? SMAX :
                               (hval < -54'sd33554432) ? SMIN : hval[25:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= 2'd0; done <= 1'b0; y <= 26'sd0;
            mu_r <= 24'd0; m <= 3'd0; k <= 3'd0; facc <= 54'sd0; r <= 54'sd0;
            for (i = 0; i < 6; i = i + 1) Fm[i] <= 26'sd0;
        end else begin
            done <= 1'b0;
            case (st)
            2'd0: if (start) begin
                dx[0] <= d0; dx[1] <= d1; dx[2] <= d2;
                dx[3] <= d3; dx[4] <= d4; dx[5] <= d5;
                mu_r  <= mu;
                m <= 3'd0; k <= 3'd0;
                facc <= 54'sd0;
                st <= 2'd1;
            end
            2'd1: begin
                if (k == 3'd0) facc <= cd * dsel;
                else           facc <= fmacc;
                if (k == 3'd5) begin
                    Fm[m] <= fmout;
                    k <= 3'd0;
                    if (m == 3'd5) begin
                        r  <= fmout;
                        m  <= 3'd4;
                        st <= 2'd2;
                    end else begin
                        m <= m + 3'd1;
                    end
                end else begin
                    k <= k + 3'd1;
                end
            end
            2'd2: begin
                r <= hval;
                if (m == 3'd0) begin
                    y    <= ysat;
                    done <= 1'b1;
                    st   <= 2'd0;
                end else begin
                    m <= m - 3'd1;
                end
            end
            default: st <= 2'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
