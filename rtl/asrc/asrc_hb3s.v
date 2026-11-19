// ============================================================================
//  asrc_hb3 — ASRC halfband x2 stage rev 3a: history in RAM (circular), one MAC.
//
//  Same function and ports as asrc_hb rev B (tb_asrc_hb / golden apply unchanged):
//    hist[j] = mem[(wp-1-j) mod L], hist[L-1-j] = mem[(wp+j) mod L], wp = next write
//    even = (sum_j c[j]*(hist[j] + hist[L-1-j]) + 2^25) >>> 26     (gain 1.0)
//    odd  = hist[K-1] = mem[(wp-K) mod L],  K = L/2
//  MAC: c*s = c*{9'b0,s[8:0]} + (c*s[26:9] << 9), ONE 27x18 multiplier (operand mux),
//  4 clk / folded MAC -> 1 + 4K + 2 clk per input sample (+ L clk clear after rst).
//
//  RAM is a plain simple-dual-port: ONE write port (st 0 / clear), ONE synchronous
//  read port (raddr muxed by state, rdq registered) -> maps onto BSRAM (SDPB).
//
//  rev 3a (verifier, 2026-11-19), vs Kilo rev 3 WIP (FAIL ~50 %):
//   M1  c_r was 26 bit: the 27-bit coefficient (max 0.318*2^27 = 42.7e6 > 2^25) was
//       truncated -> every even output wrong (all ~1700 numeric errors were even);
//   M2  c_r * s[26:9]: a part-select is UNSIGNED in Verilog -> unsigned product; now
//       through a signed 18-bit wire s_hi;
//   M3  prod_hi was cut to [37:0] (a 27x18 product needs 45 bit);
//   M4  RAM not cleared: the first L outputs read X (sim) / stale data (hw); rev B and
//       the model start from a zero history -> clear sweep after rst (L clocks, normal
//       write port, no reset loop);
//   M5  odd output was a combinational read mem[addrO] -> prevents BSRAM inference;
//       now all reads through the single registered port;
//   M6  prod_lo / prod_hi were two multiplier expressions (2 DSP); now one, operand mux.
//
//  rev 3b (verifier, 2026-11-19) — timing (rev 3a core Fmax 80.3 MHz, all worst paths:
//  BSRAM DO -> s_n adder -> m_b mux -> DSP (combinational) -> acc_n -> satv -> ev_sat):
//   * every stage registered: s_r (pre-add) | opb (operand) | prod (DSP output reg) |
//     acc (accumulate) | rnd_r (round+shift) | ev_sat (saturate);
//   * per folded MAC 5 clk issue: RA, RB, SUM, P0 (low partial), P1 (high partial);
//     product/accumulate run in a 2-stage tail that overlaps the next MAC's reads;
//   * after the last MAC: DRAIN (2 clk) -> RND -> SAT -> EV/OD.
//   Per input: 1 + 5K + 5 clk (ST1: 256).  Bit-exact with rev 3a / rev B.
// ============================================================================
`default_nettype none

module asrc_hb3s #(
    parameter integer L  = 100,          // history length = 2*K
    parameter integer AW = 6             // coefficient ROM address width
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
    input  wire signed [26:0] coef,
    input  wire               in_ch,
    output wire               out_ch
);
    localparam integer K    = L / 2;
    localparam integer AWL  = (L > 64) ? 7 : (L > 32) ? 6 : (L > 16) ? 5 : 4;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    localparam [3:0] S_IDLE = 4'd0, S_RA = 4'd1, S_RB = 4'd2, S_SUM = 4'd3, S_P0 = 4'd4,
                     S_P1 = 4'd5, S_DR = 4'd6, S_RND = 4'd7, S_SAT = 4'd8, S_EV = 4'd9,
                     S_OD = 4'd10, S_CLR = 4'd11;

    reg signed [25:0] mem [0:(2<<AWL)-1];      // two banks, each 2^AWL deep
    reg               ch_r, clr_b;
    reg signed [25:0] rdq;               // registered read data (BSRAM output)
    reg [AWL-1:0]     wp0, wp1;          // per-channel next write position
    reg [AWL-1:0]     clr_wp;             // zero-fill counter
    wire [AWL-1:0]    wp = ch_r ? wp1 : wp0;
    reg [AWL-1:0]     j;                 // folded MAC index
    reg [3:0]         st;
    reg [1:0]         dr;                // drain counter
    reg signed [25:0] a_r;
    reg signed [26:0] c_r, s_r;
    reg signed [26:0] opa;               // DSP A (coef)
    reg signed [17:0] opb;               // DSP B (low / high part of s)
    reg               v1, h1, v2, h2;    // tail valid / high-part tags
    reg signed [44:0] prod;              // DSP output register
    reg signed [53:0] acc;               // |acc| <= ~1.3*FS*2^26 < 2^52
    reg signed [53:0] rnd_r;
    reg signed [25:0] ev_sat;

    // ---- circular addresses ----
    wire [AWL:0]   ia    = {1'b0, wp} - {1'b0, j} - 1'b1;          // wp-1-j
    wire [AWL:0]   ib    = {1'b0, wp} + {1'b0, j};                 // wp+j
    wire [AWL:0]   io    = {1'b0, wp} + (L - K);                   // wp-K = wp+K (mod L)
    wire [AWL-1:0] addrA = ia[AWL] ? (ia + L) : ia[AWL-1:0];
    wire [AWL-1:0] addrB = (ib >= L) ? (ib - L) : ib[AWL-1:0];
    wire [AWL-1:0] addrO = (io >= L) ? (io - L) : io[AWL-1:0];

    // ---- single read port ----
    wire [AWL-1:0] raddr = (st == S_RA) ? addrA : (st == S_RB) ? addrB : addrO;
    always @(posedge clk) rdq <= mem[{ch_r, raddr}];

    // ---- single write port ----
    wire           we    = ((st == S_IDLE) && in_valid) || (st == S_CLR);
    wire signed [25:0] wd = (st == S_CLR) ? 26'sd0 : in_data;
    always @(posedge clk) if (we) mem[{(st == S_CLR) ? clr_b : in_ch, (st == S_CLR) ? clr_wp : ((st == S_IDLE) ? (in_ch ? wp1 : wp0) : wp)}] <= wd;

    assign in_ready  = (st == S_IDLE);
    assign caddr     = j[AW-1:0];
    assign out_valid = (st == S_EV) || (st == S_OD);
    assign out_ch    = ch_r;
    assign out_data  = (st == S_EV) ? ev_sat : rdq;          // rdq = mem[addrO] after the MACs

    // ---- tail: product and accumulate (registered) ----
    wire signed [17:0] s_lo  = {9'b0, s_r[8:0]};
    wire signed [17:0] s_hi  = s_r[26:9];
    wire signed [53:0] acc_n = acc + (h2 ? ({{9{prod[44]}}, prod} <<< 9) : {{9{prod[44]}}, prod});

    always @(posedge clk) begin
        if (rst) begin
            st <= S_CLR; wp0 <= {AWL{1'b0}}; wp1 <= {AWL{1'b0}}; clr_wp <= {AWL{1'b0}}; j <= {AWL{1'b0}}; dr <= 2'd0;
            ch_r <= 1'b0; clr_b <= 1'b0;
            a_r <= 26'sd0; c_r <= 27'sd0; s_r <= 27'sd0; opa <= 27'sd0; opb <= 18'sd0;
            v1 <= 1'b0; h1 <= 1'b0; v2 <= 1'b0; h2 <= 1'b0; prod <= 45'sd0;
            acc <= 54'sd0; rnd_r <= 54'sd0; ev_sat <= 26'sd0;
        end else begin
            // tail (always running)
            v1   <= 1'b0;
            prod <= opa * opb;
            v2   <= v1; h2 <= h1;
            if (v2) acc <= acc_n;

            case (st)
            S_CLR: begin
                if (clr_wp == L - 1) begin
                    clr_wp <= {AWL{1'b0}};
                    if (clr_b) st <= S_IDLE; else clr_b <= 1'b1;
                end else clr_wp <= clr_wp + 1'b1;
            end
            S_IDLE: if (in_valid) begin
                ch_r <= in_ch;
                if (in_ch) wp1 <= (wp1 == L - 1) ? {AWL{1'b0}} : wp1 + 1'b1;
                else       wp0 <= (wp0 == L - 1) ? {AWL{1'b0}} : wp0 + 1'b1;
                j   <= {AWL{1'b0}};
                acc <= 54'sd0;
                st  <= S_RA;
            end
            S_RA:  st <= S_RB;                                   // raddr = A
            S_RB:  begin a_r <= rdq; c_r <= coef; st <= S_SUM; end   // raddr = B, rdq = A
            S_SUM: begin s_r <= a_r + rdq; st <= S_P0; end      // rdq = B
            S_P0:  begin opa <= c_r; opb <= s_lo; v1 <= 1'b1; h1 <= 1'b0; st <= S_P1; end
            S_P1:  begin
                opa <= c_r; opb <= s_hi; v1 <= 1'b1; h1 <= 1'b1;
                if (j == K - 1) begin dr <= 2'd0; st <= S_DR; end
                else begin j <= j + 1'b1; st <= S_RA; end
            end
            S_DR:  begin                                         // let the last partials reach acc
                if (dr == 2'd2) st <= S_RND;
                dr <= dr + 2'd1;
            end
            S_RND: begin rnd_r <= (acc + 54'sd33554432) >>> 26; st <= S_SAT; end
            S_SAT: begin
                ev_sat <= (rnd_r > 54'sd33554431)  ? SMAX :
                          (rnd_r < -54'sd33554432) ? SMIN : rnd_r[25:0];
                st <= S_EV;
            end
            S_EV: if (out_ready) st <= S_OD;
            S_OD: if (out_ready) st <= S_IDLE;
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
