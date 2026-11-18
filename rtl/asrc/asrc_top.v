// ============================================================================
//  asrc_top — ASRC integration skeleton (rev 2, ASRC rev B blocks)
//
//  in (f_in, 26-bit) -> x16 halfband cascade (4 x asrc_hb rev B) -> dense stream
//  -> 6-sample dense window -> Lagrange/Farrow (asrc_lag rev B) at mu -> out (fs)
//
//  Phase accumulator: phase += inc on every out_tick; mu = phase fractional part
//  (24 bit). The fractional-position arithmetic (which dense samples form the
//  window) is intentionally simple here: the 6 newest dense samples are used, so
//  the interpolation delay (2.5 dense samples) is part of the latency. The servo
//  (PI on the LRCK-timestamp error) is external: it computes inc and stream_ok.
//
//  out_tick must be a 1-clk pulse at fs (44.1 kHz in this design). The block is
//  free-running: it always produces one output per out_tick (ASRC invariant).
// ============================================================================
`default_nettype none

module asrc_top (
    input  wire               clk,
    input  wire               rst,
    // input stream (f_in)
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    output wire               in_ready,
    // output stream (fs)
    input  wire               out_tick,
    input  wire        [39:0] inc,          // phase increment per output sample
    output reg  signed [25:0] out_data,
    output reg                out_valid,
    // diagnostics
    output reg  signed [23:0] dbg_err,      // last |inc - nominal| style metric (optional)
    output wire               dbg_dense     // 1-clk pulse per dense sample (16*f_in)
);
    // ---------------- x16 cascade ----------------
    wire               v0, r0, v1, r1, v2, r2, v3, r3;
    wire signed [25:0] y0, y1, y2, y3;
    wire [5:0] ca1; wire signed [26:0] cd1;      // rev B: 27-bit coefficients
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
    assign r3 = 1'b1;                              // dense stream is always consumed

    assign dbg_dense = v3;

    // ---------------- dense window (oldest .. newest) ----------------
    reg signed [25:0] dw [0:5];
    integer i;
    always @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < 6; i = i + 1) dw[i] <= 26'sd0;
        end else if (v3) begin
            for (i = 5; i > 0; i = i - 1) dw[i] <= dw[i-1];
            dw[0] <= y3;
        end
    end

    // ---------------- phase accumulator + Lagrange ----------------
    reg [39:0] phase;
    wire [23:0] mu = phase[39:16];
    reg  lag_start;
    wire lag_done;
    wire signed [25:0] lag_y;

    asrc_lag lag(.clk(clk), .rst(rst), .start(lag_start),
        .d0(dw[5]), .d1(dw[4]), .d2(dw[3]), .d3(dw[2]), .d4(dw[1]), .d5(dw[0]),
        .mu(mu), .y(lag_y), .done(lag_done));

    reg busy;
    always @(posedge clk) begin
        if (rst) begin
            phase <= 40'd0;
            lag_start <= 1'b0;
            busy <= 1'b0;
            out_valid <= 1'b0;
            out_data <= 26'sd0;
            dbg_err <= 24'sd0;
        end else begin
            lag_start <= 1'b0;
            out_valid <= 1'b0;
            if (out_tick && !busy) begin
                phase <= phase + inc;
                lag_start <= 1'b1;
                busy <= 1'b1;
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
