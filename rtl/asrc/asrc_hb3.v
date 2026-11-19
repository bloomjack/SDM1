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
// ============================================================================
`default_nettype none

module asrc_hb3 #(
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
    input  wire signed [26:0] coef
);
    localparam integer K    = L / 2;
    localparam integer AWL  = (L > 64) ? 7 : (L > 32) ? 6 : (L > 16) ? 5 : 4;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    localparam [2:0] S_IDLE = 3'd0, S_RA = 3'd1, S_RB = 3'd2, S_LO = 3'd3, S_HI = 3'd4,
                     S_EV = 3'd5, S_OD = 3'd6, S_CLR = 3'd7;

    reg signed [25:0] mem [0:L-1];
    reg signed [25:0] rdq;               // registered read data (BSRAM output)
    reg [AWL-1:0]     wp;                // next write position
    reg [AWL-1:0]     j;                 // folded MAC index
    reg [2:0]         st;
    reg signed [25:0] a_r;
    reg signed [26:0] c_r, s_r;
    reg signed [25:0] ev_sat;
    reg signed [53:0] acc;               // |acc| <= ~1.3*FS*2^26 < 2^52
    reg signed [44:0] p_lo;
    integer i;

    // ---- circular addresses ----
    wire [AWL:0]   ia    = {1'b0, wp} - {1'b0, j} - 1'b1;          // wp-1-j
    wire [AWL:0]   ib    = {1'b0, wp} + {1'b0, j};                 // wp+j
    wire [AWL:0]   io    = {1'b0, wp} + (L - K);                   // wp-K = wp+K (mod L)
    wire [AWL-1:0] addrA = ia[AWL] ? (ia + L) : ia[AWL-1:0];
    wire [AWL-1:0] addrB = (ib >= L) ? (ib - L) : ib[AWL-1:0];
    wire [AWL-1:0] addrO = (io >= L) ? (io - L) : io[AWL-1:0];

    // ---- single read port: address by state, data one clock later in rdq ----
    wire [AWL-1:0] raddr = (st == S_RA) ? addrA : (st == S_RB) ? addrB : addrO;
    always @(posedge clk) rdq <= mem[raddr];

    // ---- single write port ----
    wire           we    = ((st == S_IDLE) && in_valid) || (st == S_CLR);
    wire signed [25:0] wd = (st == S_CLR) ? 26'sd0 : in_data;
    always @(posedge clk) if (we) mem[wp] <= wd;

    assign in_ready  = (st == S_IDLE);
    assign caddr     = j[AW-1:0];
    assign out_valid = (st == S_EV) || (st == S_OD);
    assign out_data  = (st == S_EV) ? ev_sat : rdq;          // rdq = mem[addrO] in S_EV/S_OD

    // ---- MAC ----
    wire signed [26:0] s_n     = a_r + rdq;                   // in S_LO: a_r = A, rdq = B
    wire signed [17:0] s_lo    = {9'b0, s_n[8:0]};
    wire signed [17:0] s_hi    = s_r[26:9];
    // ONE multiplier: B operand muxed by state (S_LO: low part, S_HI: high part)
    wire signed [17:0] m_b     = (st == S_LO) ? s_lo : s_hi;
    wire signed [44:0] prod    = c_r * m_b;
    wire signed [53:0] acc_n   = acc + {{9{p_lo[44]}}, p_lo} + ({{9{prod[44]}}, prod} <<< 9);
    wire signed [53:0] shr     = (acc_n + 54'sd33554432) >>> 26;
    wire signed [25:0] satv    = (shr > 54'sd33554431)  ? SMAX :
                                 (shr < -54'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= S_CLR; wp <= {AWL{1'b0}}; j <= {AWL{1'b0}};
            acc <= 54'sd0; ev_sat <= 26'sd0;
            a_r <= 26'sd0; c_r <= 27'sd0; s_r <= 27'sd0; p_lo <= 45'sd0;
        end else begin
            case (st)
            S_CLR: begin                                       // mem[wp] <= 0 (write port)
                if (wp == L - 1) begin wp <= {AWL{1'b0}}; st <= S_IDLE; end
                else wp <= wp + 1'b1;
            end
            S_IDLE: if (in_valid) begin                        // mem[wp] <= in_data
                wp  <= (wp == L - 1) ? {AWL{1'b0}} : wp + 1'b1;
                j   <= {AWL{1'b0}};
                acc <= 54'sd0;
                st  <= S_RA;
            end
            S_RA: st <= S_RB;                                   // raddr = A
            S_RB: begin                                         // raddr = B, rdq = A
                a_r <= rdq;
                c_r <= coef;
                st  <= S_LO;
            end
            S_LO: begin                                         // rdq = B
                s_r  <= s_n;
                p_lo <= prod;
                st   <= S_HI;
            end
            S_HI: begin                                         // raddr = O (default)
                if (j == K - 1) begin
                    ev_sat <= satv;
                    st     <= S_EV;
                end else begin
                    acc <= acc_n;
                    j   <= j + 1'b1;
                    st  <= S_RA;
                end
            end
            S_EV: if (out_ready) st <= S_OD;
            S_OD: if (out_ready) st <= S_IDLE;
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
