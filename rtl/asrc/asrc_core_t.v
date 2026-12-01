// ============================================================================
//  asrc_core_t — stereo ASRC core, tick mode (verifier, 2026-11-19)
//
//  x16 cascade (4 x asrc_hb3s, L/R interleaved) -> dense ring 2 x 128 in ONE RAM
//  (1 write port, 1 synchronous read port) -> window d[n-2..n+3] read in 6 clk per
//  channel -> ONE shared asrc_lag (L then R) -> result held -> presented at the NEXT tick.
//
//  win_go/n_i/mu_i come from asrc_servo (window of the current tick).
//  legal_c = (W_c - 1) - (n + 3) >= 0, 16-bit modular (W_c, n wrap freely).
//  udf (sticky): a window was requested while not legal (output 0 for that tick).
//  ovf (sticky): a dense write would overwrite d[n-2] of the current window (128 deep).
//  late (sticky): a tick arrived before the previous window was finished.
//  udf/ovf/late clear on err_clr and on the rising edge of en (every servo preset);
//  the ovf check is active only while en (during re-acquisition no window is read).
//  DSP: 4 (cascade stages) + 1 (Lagrange) = 5.
// ============================================================================
`default_nettype none

module asrc_core_t #(
    parameter integer TWO_WIN = 0          // 1 = AA mode: also compute the window at n2/mu2
) (
    input  wire               clk,
    input  wire               rst,
    // input pairs (L then R) from the receiver
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    input  wire               in_ch,
    output wire               in_ready,
    // timing / phase
    input  wire               tick,
    input  wire               win_go,
    input  wire        [15:0] n_i,
    input  wire        [23:0] mu_i,
    input  wire        [15:0] n2_i,          // second window (AA), from the servo
    input  wire        [23:0] mu2_i,
    input  wire               err_clr,
    input  wire               en,            // servo 'run': windows valid; rising edge clears flags
    // output
    output reg  signed [25:0] out_l,
    output reg  signed [25:0] out_r,
    output reg                out_valid,
    output reg  signed [25:0] out_l2,        // second window (TWO_WIN=1): 88.2 kHz stream
    output reg  signed [25:0] out_r2,
    output reg                out_valid2,
    output reg                udf,
    output reg                ovf,
    output reg                late,
    output reg  signed [15:0] slack_l,       // telemetry: (W-1)-(n+3) at the last window
    output reg         [7:0]  udf_n,         // telemetry: saturating event counters (never cleared
    output reg         [7:0]  ovf_n,         //            except by rst)
    output wire               dbg_dense
);
    localparam integer DEPTH = 128;

    // ---------------- x16 cascade ----------------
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

    // ---------------- dense ring: 2 x 128 x 26, 1W + 1R (sync) ----------------
    reg signed [25:0] ring [0:2*DEPTH-1];
    reg signed [25:0] rdq;
    reg        [7:0]  raddr;
    reg        [15:0] W0, W1;
    reg        [15:0] n_r;
    reg               have_n;
    always @(posedge clk) rdq <= ring[raddr];
    always @(posedge clk) if (v3) ring[{c3, (c3 ? W1[6:0] : W0[6:0])}] <= y3;

    // overwrite check: writing index W would clobber d[W-128]; needed: d[n-2] and newer
    wire [15:0] wc   = c3 ? W1 : W0;
    wire [15:0] ochk = wc - n_r - 16'd126;               // >= 0  <=>  W-128 >= n-2
    always @(posedge clk) begin
        if (rst) begin W0 <= 16'd0; W1 <= 16'd0; end
        else if (v3) begin if (c3) W1 <= W1 + 16'd1; else W0 <= W0 + 16'd1; end
    end

    // ---------------- window read + shared Lagrange ----------------
    localparam [3:0] S_IDLE = 4'd0, S_RD = 4'd1, S_STL = 4'd2, S_WL = 4'd3, S_STR = 4'd4,
                     S_WR = 4'd5, S_DONE = 4'd6,
                     S_RD2 = 4'd7, S_STL2 = 4'd8, S_WL2 = 4'd9, S_STR2 = 4'd10,
                     S_WR2 = 4'd11, S_DONE2 = 4'd12;
    reg  [3:0]        st;
    reg  [3:0]        ri;                 // read issue index 0..11 (6 L then 6 R)
    reg  [3:0]        wi, wi2;            // window index: issue -> raddr (+1) -> rdq (+2)
    reg               wv, wv2;
    reg  signed [25:0] wl [0:5];
    reg  signed [25:0] wr [0:5];
    reg  [23:0]       mu_r;
    reg  [15:0]       n2_r;               // AA second window
    reg  [23:0]       mu2_r;
    reg  signed [25:0] yl2_h, yr2_h;
    reg               res2_ok;
    reg               lst, lch;
    wire              ldone;
    wire signed [25:0] ly;
    reg  signed [25:0] yl_h, yr_h;
    reg               res_ok;             // result of the last window ready
    reg               legal_r;
    reg               en_q;

    wire [3:0]  ri_r = ri - 4'd6;                     // R-bank word index (ri 6..11 -> 0..5)
    wire [2:0]  widx = (ri >= 4'd6) ? ri_r[2:0] : ri[2:0];
    wire [6:0]  wadr = n_r[6:0] - 7'd2 + {4'd0, widx};
    wire [6:0]  wadr2 = n2_r[6:0] - 7'd2 + {4'd0, widx};
    wire [15:0] sl_n = W0 - n_i - 16'd4;
    wire [15:0] sr_n = W1 - n_i - 16'd4;
    wire [15:0] sl_n2 = W0 - n2_i - 16'd4;
    wire [15:0] sr_n2 = W1 - n2_i - 16'd4;

    asrc_lag lag(.clk(clk), .rst(rst), .start(lst),
        .d0(lch ? wr[0] : wl[0]), .d1(lch ? wr[1] : wl[1]), .d2(lch ? wr[2] : wl[2]),
        .d3(lch ? wr[3] : wl[3]), .d4(lch ? wr[4] : wl[4]), .d5(lch ? wr[5] : wl[5]),
        .mu(mu_r), .y(ly), .done(ldone));

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; ri <= 4'd0; wi <= 4'd0; wv <= 1'b0; wi2 <= 4'd0; wv2 <= 1'b0; raddr <= 8'd0;
            mu_r <= 24'd0; lst <= 1'b0; lch <= 1'b0; n_r <= 16'd0; have_n <= 1'b0;
            yl_h <= 26'sd0; yr_h <= 26'sd0; res_ok <= 1'b0; legal_r <= 1'b0;
            yl2_h <= 26'sd0; yr2_h <= 26'sd0; res2_ok <= 1'b0; n2_r <= 16'd0; mu2_r <= 24'd0;
            out_l <= 26'sd0; out_r <= 26'sd0; out_valid <= 1'b0;
            out_l2 <= 26'sd0; out_r2 <= 26'sd0; out_valid2 <= 1'b0;
            udf <= 1'b0; ovf <= 1'b0; late <= 1'b0; slack_l <= 16'sd0;
            udf_n <= 8'd0; ovf_n <= 8'd0; en_q <= 1'b0;
            for (i = 0; i < 6; i = i + 1) begin wl[i] <= 26'sd0; wr[i] <= 26'sd0; end
        end else begin
            lst <= 1'b0;
            out_valid <= 1'b0;
            out_valid2 <= 1'b0;
            en_q <= en;
            if (err_clr || (en && !en_q)) begin udf <= 1'b0; ovf <= 1'b0; late <= 1'b0; end
            if (!en) have_n <= 1'b0;

            // present the previous window's result at the tick
            if (tick) begin
                if (res_ok) begin
                    out_l <= yl_h; out_r <= yr_h; out_valid <= 1'b1; res_ok <= 1'b0;
                end else if (st != S_IDLE)
                    late <= 1'b1;
                if (TWO_WIN) begin
                    if (res2_ok) begin
                        out_l2 <= yl2_h; out_r2 <= yr2_h; out_valid2 <= 1'b1; res2_ok <= 1'b0;
                    end else if (st != S_IDLE)
                        late <= 1'b1;
                end
            end

            if (v3 && en && have_n && !ochk[15]) begin
                ovf <= 1'b1; if (ovf_n != 8'hFF) ovf_n <= ovf_n + 8'd1;
            end

            // raddr is registered at issue (+1), rdq one clk later (+2): capture with wv2/wi2
            wv  <= 1'b0;
            wv2 <= wv; wi2 <= wi;
            if (wv2) begin
                if (wi2 < 4'd6) wl[wi2[2:0]] <= rdq; else wr[wi2 - 4'd6] <= rdq;
            end

            case (st)
            S_IDLE: if (win_go && en) begin
                n_r <= n_i; have_n <= 1'b1; mu_r <= mu_i;
                n2_r <= n2_i; mu2_r <= mu2_i;
                slack_l <= sl_n;
                if (sl_n[15] || sr_n[15] || (TWO_WIN && (sl_n2[15] || sr_n2[15]))) begin
                    udf <= 1'b1; yl_h <= 26'sd0; yr_h <= 26'sd0;
                    yl2_h <= 26'sd0; yr2_h <= 26'sd0; res_ok <= 1'b1; res2_ok <= 1'b1;
                    if (udf_n != 8'hFF) udf_n <= udf_n + 8'd1;
                end else begin
                    ri <= 4'd0; st <= S_RD;
                end
            end
            S_RD: begin                                       // 12 reads: L d[n-2..n+3], R same
                raddr <= {ri >= 4'd6, wadr};
                wi <= ri; wv <= 1'b1;
                if (ri == 4'd11) st <= S_STL;
                ri <= ri + 4'd1;
            end
            S_STL: if (!wv && !wv2) begin lch <= 1'b0; lst <= 1'b1; st <= S_WL; end   // last R word landed
            S_WL:  if (ldone) begin yl_h <= ly; lch <= 1'b1; st <= S_STR; end
            S_STR: begin lst <= 1'b1; st <= S_WR; end
            S_WR:  if (ldone) begin yr_h <= ly; st <= S_DONE; end
            S_DONE: begin
                res_ok <= 1'b1;
                if (TWO_WIN) begin mu_r <= mu2_r; ri <= 4'd0; st <= S_RD2; end
                else st <= S_IDLE;
            end
            S_RD2: begin                                      // AA: 12 reads at n2_r
                raddr <= {ri >= 4'd6, wadr2};
                wi <= ri; wv <= 1'b1;
                if (ri == 4'd11) st <= S_STL2;
                ri <= ri + 4'd1;
            end
            S_STL2: if (!wv && !wv2) begin lch <= 1'b0; lst <= 1'b1; st <= S_WL2; end
            S_WL2:  if (ldone) begin yl2_h <= ly; lch <= 1'b1; st <= S_STR2; end
            S_STR2: begin lst <= 1'b1; st <= S_WR2; end
            S_WR2:  if (ldone) begin yr2_h <= ly; st <= S_DONE2; end
            S_DONE2: begin res2_ok <= 1'b1; st <= S_IDLE; end
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
