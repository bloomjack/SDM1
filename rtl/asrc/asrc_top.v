// ============================================================================
//  asrc_top — ASRC data path (rev 2, per asrc_resample_ref.py spec)
//
//  x (f_in, 26-bit) -> x16 halfband cascade (asrc_hb rev B) -> dense ring (128)
//  -> window d[n-2..n+3] -> Lagrange (asrc_lag rev B) at mu -> y (fs)
//
//  Position: phi unsigned, FRAC = 40 (units = dense samples)
//      n  = phi >> 40            mu = (phi >> 16) & 0xFFFFFF   (unsigned!)
//      window = d[n-2]..d[n+3];  legal iff n + 3 <= W - 1
//      y = lagrange(window, mu);  phi += R  (R = 16*fs_in/fs_out*2^40, servo trims it)
//  phi starts at 2<<40 (first legal window starts at d[0]).
//
//  rev 2a (verifier, 2026-11-19):
//   * legal = modular 16-bit slack (rev 2: absolute 33-bit compare fired early when W
//     wrapped after 2^32 dense samples = 1.55 h @ 48k -> one output from unwritten cells);
//   * parameter OFS: reset value offset of W and phi for the wrap test (0 in hardware).
// ============================================================================
`default_nettype none

module asrc_top #(
    parameter [31:0] OFS = 32'd0          // test only: start W / n at OFS (wrap test)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    output wire               in_ready,
    input  wire        [45:0] R,              // phase increment per output (servo), 16*f_in/f_out*2^40
    output reg  signed [25:0] out_data,
    output reg                out_valid,
    output wire               dbg_dense       // 1-clk pulse per dense sample
);
    localparam integer DEPTH = 128;

    // ---------------- x16 cascade ----------------
    wire               v0, r0, v1, r1, v2, r2, v3, r3;
    wire signed [25:0] y0, y1, y2, y3;
    wire [5:0] ca1; wire signed [26:0] cd1;
    wire [3:0] ca2; wire signed [26:0] cd2;
    wire [2:0] ca3; wire signed [26:0] cd3;
    wire [2:0] ca4; wire signed [26:0] cd4;

    asrc_coef_1 c1(.addr(ca1), .data(cd1));
    asrc_coef_2 c2(.addr(ca2), .data(cd2));
    asrc_coef_3 c3(.addr(ca3), .data(cd3));
    asrc_coef_4 c4(.addr(ca4), .data(cd4));

    asrc_hb #(.L(100), .AW(6)) s0(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
        .in_ready(in_ready), .out_valid(v0), .out_data(y0), .out_ready(r0), .caddr(ca1), .coef(cd1));
    asrc_hb #(.L(18), .AW(4))  s1(.clk(clk), .rst(rst), .in_valid(v0), .in_data(y0),
        .in_ready(r0), .out_valid(v1), .out_data(y1), .out_ready(r1), .caddr(ca2), .coef(cd2));
    asrc_hb #(.L(14), .AW(3))  s2(.clk(clk), .rst(rst), .in_valid(v1), .in_data(y1),
        .in_ready(r1), .out_valid(v2), .out_data(y2), .out_ready(r2), .caddr(ca3), .coef(cd3));
    asrc_hb #(.L(14), .AW(3))  s3(.clk(clk), .rst(rst), .in_valid(v2), .in_data(y2),
        .in_ready(r2), .out_valid(v3), .out_data(y3), .out_ready(r3), .caddr(ca4), .coef(cd4));
    assign r3 = 1'b1;
    assign dbg_dense = v3;

    // ---------------- dense ring buffer ----------------
    reg signed [25:0] ring [0:DEPTH-1];
    reg [31:0]        W;                       // dense samples written (absolute)
    integer i;
    always @(posedge clk) begin
        if (rst) begin
            W <= OFS;
            for (i = 0; i < DEPTH; i = i + 1) ring[i] <= 26'sd0;
        end else if (v3) begin
            ring[W[6:0]] <= y3;
            W <= W + 32'd1;
        end
    end

    // ---------------- phase / window / lagrange ----------------
    reg  [71:0]       phi;                    // 32-bit integer part + 40 fractional bits
    reg  [31:0]       n;
    reg  [23:0]       mu_r;
    reg signed [25:0] win [0:5];
    reg               lag_start, busy;
    // debug latches for the testbench (values of the output just produced)
    reg [31:0]        dbg_n;
    reg [23:0]        dbg_mu;
    reg signed [25:0] dbg_w [0:5];
    wire              lag_done;
    wire signed [25:0] lag_y;

    asrc_lag lag(.clk(clk), .rst(rst), .start(lag_start),
        .d0(win[0]), .d1(win[1]), .d2(win[2]), .d3(win[3]), .d4(win[4]), .d5(win[5]),
        .mu(mu_r), .y(lag_y), .done(lag_done));

    // rev 2a (verifier): MODULAR slack. W and n are free-running counters that wrap
    // (W after 2^32 dense samples = 1.55 h @ 48k); an absolute compare fires early at
    // the wrap (W-1 -> 2^33-1) and reads unwritten ring cells (one bad output, a click).
    // slack = (W-1) - (n+3) in 16-bit two's complement; |slack| << 2^15 always.
    wire [15:0] slack   = W[15:0] - n[15:0] - 16'd4;
    wire        legal   = !slack[15];

    // window read (combinational, addressed by n)
    wire [6:0] a0 = n[6:0] - 7'd2;
    wire [6:0] a1 = n[6:0] - 7'd1;
    wire [6:0] a2 = n[6:0];
    wire [6:0] a3 = n[6:0] + 7'd1;
    wire [6:0] a4 = n[6:0] + 7'd2;
    wire [6:0] a5 = n[6:0] + 7'd3;

    always @(posedge clk) begin
        if (rst) begin
            phi <= ({40'd0, OFS} + 72'd2) << 40;     // 2 << 40 (first legal window at d[0])
            n <= OFS + 32'd2;                        // phi0 = 2<<40
            mu_r <= 24'd0;
            lag_start <= 1'b0;
            busy <= 1'b0;
            out_valid <= 1'b0;
            out_data <= 26'sd0;
            for (i = 0; i < 6; i = i + 1) begin win[i] <= 26'sd0; dbg_w[i] <= 26'sd0; end
            dbg_n <= 32'd0; dbg_mu <= 24'd0;
        end else begin
            lag_start <= 1'b0;
            out_valid <= 1'b0;
            if (!busy && legal) begin
                win[0] <= ring[a0]; win[1] <= ring[a1]; win[2] <= ring[a2];
                win[3] <= ring[a3]; win[4] <= ring[a4]; win[5] <= ring[a5];
                mu_r <= phi[39:16];                       // top 24 fractional bits, unsigned
                dbg_n  <= n;
                dbg_mu <= phi[39:16];
                dbg_w[0] <= ring[a0]; dbg_w[1] <= ring[a1]; dbg_w[2] <= ring[a2];
                dbg_w[3] <= ring[a3]; dbg_w[4] <= ring[a4]; dbg_w[5] <= ring[a5];
                lag_start <= 1'b1;
                busy <= 1'b1;
                phi <= phi + {{26{1'b0}}, R};
                n <= (phi + {{26{1'b0}}, R}) >> 40;
            end
            if (lag_done) begin
                out_data <= lag_y;
                out_valid <= 1'b1;
                busy <= 1'b0;
            end
        end
    end

endmodule

`default_nettype wire
