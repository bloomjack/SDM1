// ============================================================================
//  asrc_fd — ASRC v2 core: one fractional-delay kernel evaluated at the output
//            instants on the INPUT samples
//
//  Replaces the x16 halfband cascade + dense ring + 6-tap Lagrange. The kernel is
//  band-limited to fs_out/2, so this block also provides the anti-alias filtering the
//  old chain never had (SPEC_ASRC_V2.md).
//
//  Schedule per tap, rev B (verifier, 2026-11-20). Both read ports are registered: an
//  address presented on clock edge E is read by the RAM/ROM on edge E+1, its data can be
//  latched on edge E+2. The coefficient port is used twice per tap (c0, c1):
//
//      (prev L3 / IDLE)  caddr <= c0(j) = cbase + j,  raddr <= n0 + j
//      L0  caddr <= c1(j) = cbase + stride + j
//      L1  c0_r <= c0(j),  x_r <= x(j)
//      L2  c1_r <= c1(j),  A += c0*x
//      L3  B += (c1-c0)*x;  caddr <= c0(j+1), raddr <= n0+j+1;  next tap or finish
//
//  rev A bugs (DC test could not see them, sum(c1-c0) = 0 for a constant input):
//   * c1 was latched one clock too early (it captured c0 again);
//   * the c1 address was cbase + stride WITHOUT + j (always tap 0 of phase+1, ~0).
//
//  Final: y = (A + (frac*B + 8)/16 + 2^16) >> 17, saturated to 26 bit.
//  The phase is interpolated once per output, not per tap.
//
//  Address: coefficient = (phase << SH) + j, SH = 7 for K48/K32 and 8 for K96 (tables
//  are padded to a power of two), so no multiplier is in the address path.
//
//  Timing: 4 clk per tap. At 96 kHz (N=220) that is 880 clk per output; the fs tick
//  gives 2560 clk for both channels, so the core uses ~69 % of that budget. At 48 kHz
//  it is 440 clk, ~34 %.
// ============================================================================
`default_nettype none

module asrc_fd (
    input  wire               clk,
    input  wire               rst,
    // history write
    input  wire               wr_en,
    input  wire               wr_ch,
    input  wire signed [25:0] wr_data,
    // one output request
    input  wire               start,        // pulse; ignored while busy
    input  wire               ch,           // channel to resample
    input  wire [1:0]         ksel,         // 0 = K48, 1 = K96, 2 = K32
    input  wire [8:0]         n0,           // ring index of the OLDEST window sample
    input  wire [7:0]         mu_q,         // [7:4] phase, [3:0] fraction (0..15)
    output reg  signed [25:0] out_data,
    output reg                out_valid,
    output reg                busy
);
    // ---------------- history: 2 channels x 256, one write and one read port ------
    reg  signed [25:0] hist [0:511];
    reg  [7:0]         wp_l, wp_r;

    always @(posedge clk) if (wr_en) hist[{wr_ch, (wr_ch ? wp_r : wp_l)}] <= wr_data;

    always @(posedge clk) begin
        if (rst) begin
            wp_l <= 8'd0;
            wp_r <= 8'd0;
        end else if (wr_en) begin
            if (wr_ch) wp_r <= wp_r + 8'd1;
            else       wp_l <= wp_l + 8'd1;
        end
    end

    // ---------------- registered read ports ----------------
    reg  [12:0]        caddr;
    wire signed [17:0] c_rom;
    asrc_fd_coef #(.AW(13)) coef (.clk(clk), .sel(ksel), .addr(caddr), .c(c_rom));

    reg  [8:0]         raddr;
    reg  signed [25:0] x_q;
    always @(posedge clk) x_q <= hist[raddr];

    // ---------------- pipeline registers ----------------
    reg  signed [25:0] x_r;
    reg  signed [17:0] c0_r, c1_r;
    reg  signed [45:0] acc_a, acc_b;
    reg  [3:0]         frac;
    reg  [2:0]         st;
    reg  [8:0]         j;
    reg                ch_r;
    reg  [12:0]        cbase;
    reg  [8:0]         nsel;

    localparam [2:0] S_IDLE = 3'd0, S_L0 = 3'd1, S_L1 = 3'd2, S_L2 = 3'd3, S_L3 = 3'd4;

    wire signed [17:0] cdiff  = c1_r - c0_r;
    wire signed [43:0] prod_a = c0_r * x_r;
    wire signed [43:0] prod_b = cdiff * x_r;
    wire signed [45:0] acc_a_n = acc_a + {{2{prod_a[43]}}, prod_a};
    wire signed [45:0] acc_b_n = acc_b + {{2{prod_b[43]}}, prod_b};

    wire signed [50:0] bf   = acc_b_n * $signed({1'b0, frac});
    wire signed [50:0] bq   = (bf + 51'sd8) >>> 4;
    wire signed [50:0] asum = {{5{acc_a[45]}}, acc_a};        // A already has tap j
    wire signed [50:0] yraw = (asum + bq + 51'sd65536) >>> 17;
    wire signed [25:0] ysat = (yraw > 51'sd33554431) ? 26'sd33554431 :
                              (yraw < -51'sd33554432) ? -26'sd33554432 : yraw[25:0];

    wire [8:0]  n_sel  = (ksel == 2'd1) ? 9'd220 : (ksel == 2'd2) ? 9'd112 : 9'd110;
    wire [12:0] stride = (ksel == 2'd1) ? 13'd256 : 13'd128;

    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; busy <= 1'b0; out_valid <= 1'b0; out_data <= 26'sd0;
            j <= 9'd0; nsel <= 9'd110; ch_r <= 1'b0; cbase <= 13'd0; caddr <= 13'd0;
            raddr <= 9'd0; x_q <= 26'sd0; x_r <= 26'sd0; c0_r <= 18'sd0; c1_r <= 18'sd0;
            acc_a <= 46'sd0; acc_b <= 46'sd0; frac <= 4'd0;
        end else begin
            out_valid <= 1'b0;

            case (st)
            S_IDLE: begin
                if (start) begin
                    busy   <= 1'b1;
                    ch_r   <= ch;
                    frac   <= mu_q[3:0];
                    nsel   <= n_sel;
                    cbase  <= (ksel == 2'd1) ? ({5'd0, mu_q[7:4]} << 8)
                                             : ({5'd0, mu_q[7:4]} << 7);
                    caddr  <= (ksel == 2'd1) ? ({5'd0, mu_q[7:4]} << 8)
                                             : ({5'd0, mu_q[7:4]} << 7);
                    raddr  <= {ch, n0[7:0]};
                    j      <= 9'd0;
                    acc_a  <= 46'sd0;
                    acc_b  <= 46'sd0;
                    st     <= S_L0;
                end
            end

            S_L0: begin                        // c0(j) address is in the ROM pipe
                caddr <= cbase + stride + {4'd0, j};       // c1(j)
                st    <= S_L1;
            end

            S_L1: begin                        // c0(j), x(j) valid
                c0_r <= c_rom;
                x_r  <= x_q;
                st   <= S_L2;
            end

            S_L2: begin                        // c1(j) valid
                c1_r  <= c_rom;
                acc_a <= acc_a_n;
                st    <= S_L3;
            end

            S_L3: begin                        // B += (c1-c0)*x
                acc_b <= acc_b_n;
                caddr <= cbase + {4'd0, j} + 13'd1;      // c0(j+1)
                raddr <= {ch_r, (raddr[7:0] + 8'd1)};    // x(j+1)
                if (j == nsel - 9'd1) begin
                    out_data  <= ysat;
                    out_valid <= 1'b1;
                    busy      <= 1'b0;
                    st        <= S_IDLE;
                end else begin
                    j  <= j + 9'd1;
                    st <= S_L0;
                end
            end

            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
