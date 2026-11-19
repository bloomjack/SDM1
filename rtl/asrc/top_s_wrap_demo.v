// ============================================================================
//  asrc_top_s — stereo ASRC data path (step B-2): one phi, per-channel dense
//  rings, two Lagrange instances (L and R) started on the same output event.
//  Function/trace identical to asrc_top rev 2a for each channel.
// ============================================================================
`default_nettype none

module asrc_top_s (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    input  wire               in_ch,
    output wire               in_ready,
    input  wire        [45:0] R,
    output reg  signed [25:0] out_l,
    output reg  signed [25:0] out_r,
    output reg                out_valid,
    output wire               dbg_dense
);
    localparam integer DEPTH = 128;

    // ---------------- x16 cascade (stereo stage) ----------------
    wire               v0, r0, v1, r1, v2, r2, v3, r3;
    wire signed [25:0] y0, y1, y2, y3;
    wire               c0, c1, c2, c3;
    wire [5:0] ca1; wire signed [26:0] cd1;
    wire [3:0] ca2; wire signed [26:0] cd2;
    wire [2:0] ca3; wire signed [26:0] cd3;
    wire [2:0] ca4; wire signed [26:0] cd4;

    asrc_coef_1 c1r(.addr(ca1), .data(cd1));
    asrc_coef_2 c2r(.addr(ca2), .data(cd2));
    asrc_coef_3 c3r(.addr(ca3), .data(cd3));
    asrc_coef_4 c4r(.addr(ca4), .data(cd4));

    asrc_hb3s #(.L(100), .AW(6)) s0(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
        .in_ch(in_ch), .in_ready(in_ready), .out_valid(v0), .out_ch(c0), .out_data(y0),
        .out_ready(r0), .caddr(ca1), .coef(cd1));
    asrc_hb3s #(.L(18), .AW(4))  s1(.clk(clk), .rst(rst), .in_valid(v0), .in_data(y0),
        .in_ch(c0), .in_ready(r0), .out_valid(v1), .out_ch(c1), .out_data(y1),
        .out_ready(r1), .caddr(ca2), .coef(cd2));
    asrc_hb3s #(.L(14), .AW(3))  s2(.clk(clk), .rst(rst), .in_valid(v1), .in_data(y1),
        .in_ch(c1), .in_ready(r1), .out_valid(v2), .out_ch(c2), .out_data(y2),
        .out_ready(r2), .caddr(ca3), .coef(cd3));
    asrc_hb3s #(.L(14), .AW(3))  s3(.clk(clk), .rst(rst), .in_valid(v2), .in_data(y2),
        .in_ch(c2), .in_ready(r2), .out_valid(v3), .out_ch(c3), .out_data(y3),
        .out_ready(r3), .caddr(ca4), .coef(cd4));
    assign r3 = 1'b1;
    assign dbg_dense = v3;

    // ---------------- per-channel dense rings ----------------
    reg signed [25:0] ring [0:2*DEPTH-1];
    reg [15:0]        W0, W1;
    integer i;
    always @(posedge clk) begin
        if (rst) begin
            W0 <= 16'd64536; W1 <= 16'd64536;
            for (i = 0; i < 2*DEPTH; i = i + 1) ring[i] <= 26'sd0;
        end else if (v3) begin
            if (c3) begin ring[{1'b1, W1[6:0]}] <= y3; W1 <= W1 + 16'd1; end
            else    begin ring[{1'b0, W0[6:0]}] <= y3; W0 <= W0 + 16'd1; end
        end
    end

    // ---------------- phase (shared) ----------------
    reg  [71:0]       phi;
    reg  [31:0]       n;
    reg  [23:0]       mu_r;
    reg  signed [25:0] winl [0:5];
    reg  signed [25:0] winr [0:5];
    reg               sl, sr;
    wire              dl, dr;
    wire signed [25:0] yl, yr;

    asrc_lag lagL(.clk(clk), .rst(rst), .start(sl), .d0(winl[0]), .d1(winl[1]), .d2(winl[2]),
        .d3(winl[3]), .d4(winl[4]), .d5(winl[5]), .mu(mu_r), .y(yl), .done(dl));
    asrc_lag lagR(.clk(clk), .rst(rst), .start(sr), .d0(winr[0]), .d1(winr[1]), .d2(winr[2]),
        .d3(winr[3]), .d4(winr[4]), .d5(winr[5]), .mu(mu_r), .y(yr), .done(dr));

    wire [6:0] a0 = n[6:0] - 7'd2, a1 = n[6:0] - 7'd1, a2 = n[6:0];
    wire [6:0] a3 = n[6:0] + 7'd1, a4 = n[6:0] + 7'd2, a5 = n[6:0] + 7'd3;

    wire [32:0] n3 = {1'b0, n} + 33'd3;
    wire        ok_l = (n3 <= {17'd0, W0} - 33'd1);
    wire        ok_r = (n3 <= {17'd0, W1} - 33'd1);

    reg busy, got;
    always @(posedge clk) begin
        if (rst) begin
            phi <= (72'd64536 + 72'd2) << 40; n <= 32'd64536 + 32'd2; mu_r <= 24'd0;
            sl <= 1'b0; sr <= 1'b0; busy <= 1'b0; got <= 1'b0;
            out_l <= 26'sd0; out_r <= 26'sd0; out_valid <= 1'b0;
            for (i = 0; i < 6; i = i + 1) begin winl[i] <= 26'sd0; winr[i] <= 26'sd0; end
        end else begin
            sl <= 1'b0; sr <= 1'b0; out_valid <= 1'b0;
            if (!busy && ok_l && ok_r) begin
                winl[0] <= ring[{1'b0, a0}]; winl[1] <= ring[{1'b0, a1}]; winl[2] <= ring[{1'b0, a2}];
                winl[3] <= ring[{1'b0, a3}]; winl[4] <= ring[{1'b0, a4}]; winl[5] <= ring[{1'b0, a5}];
                winr[0] <= ring[{1'b1, a0}]; winr[1] <= ring[{1'b1, a1}]; winr[2] <= ring[{1'b1, a2}];
                winr[3] <= ring[{1'b1, a3}]; winr[4] <= ring[{1'b1, a4}]; winr[5] <= ring[{1'b1, a5}];
                mu_r <= phi[39:16];
                sl <= 1'b1; sr <= 1'b1;
                busy <= 1'b1;
                phi <= phi + {{26{1'b0}}, R};
                n <= (phi + {{26{1'b0}}, R}) >> 40;
            end
            if (busy && dl && dr) begin
                out_l <= yl; out_r <= yr; out_valid <= 1'b1; busy <= 1'b0;
            end
        end
    end

endmodule

`default_nettype wire
