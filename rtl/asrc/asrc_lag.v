// ============================================================================
//  asrc_lag — 6-tap 5th-order Lagrange interpolator (Horner on mu)      rev C
//
//  Function identical to rev B (bit-exact with asrc_model.lagrange()):
//    F_m = (sum_k f[m][k]*d[k] + 2^21) >>> 22            (f: Q2.22 ROM, m,k = 0..5)
//    r = F_5;  for m = 4..0:  r = ((r*mu) >>> 24) + F_m;  y = sat26(r)
//
//  rev C (verifier, 2026-11-19) — resources/timing, vs rev B (3 x MULT27X36 +
//  MULT12X12 = 6.5 DSP, Fmax 58 MHz: ROM addr m*6+k -> ROM -> 26x26 -> adder -> r in ONE clk):
//   * ONE 27x18 multiplier (1 MULTALU27X18 / DSP), every product as two partials:
//       F phase : c * d = c*{10'b0,d[7:0]} + (c*d[25:8] << 8)      (A = coef, 24 bit used)
//       H phase : mu * r = mu*{6'b0,r[11:0]} + (mu*r[29:12] << 12) (A = {3'b0,mu})
//   * fully pipelined: issue -> operand regs -> product reg -> accumulate (3 stages),
//     F phase streams 72 partials back-to-back; ROM address is a counter (no m*6+k);
//   * r is 30 bit: |r| <= sum|F_m| <= 8.18*FS = 2^28.03 (rigorous, mu < 1) -> exact;
//     F_m stored 28 bit (|F_m| <= 2.67*FS).
//   Latency: start -> done = 72 + 3 (F) + 5 x 5 (H) + 2 ~ 103 clk.
//  rev C1 (verifier, 2026-11-19) — timing: two more register cuts, bit-exact with rev C:
//   * F: the row sum is registered (fsum_r) and rounded/written to Fm one clk later;
//   * H: mu*r is registered (hsum_r) and r = (hsum_r >>> 24) + F_m one clk later
//     (uses the spare Horner micro-step).  Latency 103 clk.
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
    localparam signed [29:0] YMAX = 30'sd33554431;
    localparam signed [29:0] YMIN = -30'sd33554432;

    // ---------------- control ----------------
    localparam [1:0] S_IDLE = 2'd0, S_F = 2'd1, S_H = 2'd2, S_END = 2'd3;
    reg [1:0]  st;
    reg [5:0]  ca;                 // ROM address = 6*m + k (counter)
    reg [2:0]  k;                  // tap index for the data mux
    reg        part;               // 0 = low partial, 1 = high partial
    reg        issue_f;            // F-phase issue active
    reg [2:0]  hm;                 // Horner m (4..0)
    reg [2:0]  hstep;              // Horner micro-step

    reg signed [25:0] dx0, dx1, dx2, dx3, dx4, dx5;   // 6 scalars, not dx[0:5]:
                                                      // a small array was mapped to BSRAM and
                                                      // DO -> mux -> DSP A became the worst
                                                      // path (-0.13 ns, 28/28 DSP build)
    reg        [23:0] mu_r;
    reg signed [27:0] Fm [0:5];
    reg signed [29:0] r;

    // ---------------- coefficient ROM ----------------
    wire signed [25:0] cd;
    asrc_lag_coef rom(.addr(ca), .data(cd));

    // ---------------- datapath: stage 1 (operands), stage 2 (product), stage 3 (acc) --
    // rev H7b (verifier F2): the synthesizer merged these with a foreign high-fanout register
    // (asrc_hb3s s0, fanout 54) and skipped the DSP input register: 3.7 ns of routing into
    // A/B and tSu = -3.1 ns. syn_preserve keeps them as real flip-flops next to the DSP.
    reg signed [26:0] opa /* synthesis syn_preserve = 1 */;
    reg signed [17:0] opb /* synthesis syn_preserve = 1 */;
    reg               v1, p1, l1; reg [2:0] m1;    // valid, part, last-of-row, row
    reg signed [44:0] prod /* synthesis syn_preserve = 1 */;
    reg               v2, p2, l2; reg [2:0] m2;
    reg signed [55:0] facc;        // F accumulator: |sum| <= 1.25*2^25*2^22*6 < 2^53
    reg               hv1, hp1, hv2, hp2;          // Horner partial tags
    reg signed [55:0] hacc;        // mu*r: < 2^24 * 2^29 = 2^53
    reg signed [55:0] fsum_r, hsum_r;
    reg               fpend; reg [2:0] fm_r;

    wire signed [25:0] dk     = (k == 3'd0) ? dx0 : (k == 3'd1) ? dx1 : (k == 3'd2) ? dx2 :
                                (k == 3'd3) ? dx3 : (k == 3'd4) ? dx4 : dx5;
    wire signed [17:0] d_lo   = {10'b0, dk[7:0]};
    wire signed [17:0] d_hi   = dk[25:8];
    wire signed [17:0] r_lo   = {6'b0, r[11:0]};
    wire signed [17:0] r_hi   = r[29:12];

    wire signed [55:0] prod_x = {{11{prod[44]}}, prod};
    wire signed [55:0] facc_n = facc + (p2 ? (prod_x <<< 8) : prod_x);
    wire signed [55:0] fround = (fsum_r + 56'sd2097152) >>> 22;
    wire signed [55:0] hacc_n = hacc + (hp2 ? (prod_x <<< 12) : prod_x);
    wire signed [29:0] r_next = (hsum_r >>> 24) + Fm[hm];

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; done <= 1'b0; y <= 26'sd0;
            ca <= 6'd0; k <= 3'd0; part <= 1'b0; issue_f <= 1'b0; hm <= 3'd4; hstep <= 3'd0;
            mu_r <= 24'd0; r <= 30'sd0;
            // rev H7a tried dropping the reset on opa/opb/prod so the synthesizer could
            // absorb them as DSP registers: Fmax went from 113.35 to 108.38 MHz (4:1), so
            // the reset is not what blocks absorption. Restored.
            opa <= 27'sd0; opb <= 18'sd0; prod <= 45'sd0;
            v1 <= 1'b0; p1 <= 1'b0; l1 <= 1'b0; m1 <= 3'd0;
            v2 <= 1'b0; p2 <= 1'b0; l2 <= 1'b0; m2 <= 3'd0;
            hv1 <= 1'b0; hp1 <= 1'b0; hv2 <= 1'b0; hp2 <= 1'b0;
            facc <= 56'sd0; hacc <= 56'sd0; fsum_r <= 56'sd0; hsum_r <= 56'sd0; fpend <= 1'b0; fm_r <= 3'd0;
            for (i = 0; i < 6; i = i + 1) Fm[i] <= 28'sd0;
        end else begin
            done <= 1'b0;
            // default: no new operands
            v1 <= 1'b0; l1 <= 1'b0; hv1 <= 1'b0;

            // ---------- issue ----------
            case (st)
            S_IDLE: if (start) begin
                dx0 <= d0; dx1 <= d1; dx2 <= d2; dx3 <= d3; dx4 <= d4; dx5 <= d5;
                mu_r <= mu;
                ca <= 6'd0; k <= 3'd0; part <= 1'b0; issue_f <= 1'b1;
                facc <= 56'sd0;
                st <= S_F;
            end
            S_F: begin
                if (issue_f) begin
                    opa <= {cd[25], cd};                     // coef (Q2.22, 24 bit used)
                    opb <= part ? d_hi : d_lo;
                    v1  <= 1'b1; p1 <= part;
                    l1  <= part && (k == 3'd5);
                    m1  <= ca / 6;                           // constant divide of a counter value
                    if (part) begin
                        part <= 1'b0;
                        if (k == 3'd5) begin
                            k <= 3'd0;
                            if (ca == 6'd35) issue_f <= 1'b0;
                            else ca <= ca + 6'd1;
                        end else begin
                            k <= k + 3'd1; ca <= ca + 6'd1;
                        end
                    end else part <= 1'b1;
                end else if (!v1 && !v2 && !fpend) begin
                    // pipeline drained (last F_m written) -> Horner
                    r <= Fm[5][27] ? {{2{1'b1}}, Fm[5]} : {2'b00, Fm[5]};
                    hm <= 3'd4; hstep <= 3'd0; hacc <= 56'sd0;
                    st <= S_H;
                end
            end
            S_H: begin
                case (hstep)
                3'd0: begin opa <= {3'b0, mu_r}; opb <= r_lo; hv1 <= 1'b1; hp1 <= 1'b0; hstep <= 3'd1; end
                3'd1: begin opa <= {3'b0, mu_r}; opb <= r_hi; hv1 <= 1'b1; hp1 <= 1'b1; hstep <= 3'd2; end
                3'd2: hstep <= 3'd3;                         // products in flight
                3'd3: hstep <= 3'd4;
                default: begin                               // hstep 4: hsum_r valid -> r
                    r <= r_next;
                    hstep <= 3'd0; hacc <= 56'sd0;
                    if (hm == 3'd0) st <= S_END;
                    else hm <= hm - 3'd1;
                end
                endcase
            end
            S_END: begin
                y    <= (r > YMAX) ? YMAX[25:0] : (r < YMIN) ? YMIN[25:0] : r[25:0];
                done <= 1'b1;
                st   <= S_IDLE;
            end
            endcase

            // ---------- stage 2: product (one multiplier) ----------
            prod <= opa * opb;
            v2 <= v1; p2 <= p1; l2 <= l1; m2 <= m1;
            hv2 <= hv1; hp2 <= hp1;

            // ---------- stage 3: accumulate ----------
            fpend <= 1'b0;
            if (v2) begin
                if (l2) begin
                    fsum_r <= facc_n; fm_r <= m2; fpend <= 1'b1;   // row complete
                    facc   <= 56'sd0;
                end else
                    facc <= facc_n;
            end
            if (fpend) Fm[fm_r] <= fround[27:0];
            if (hv2) begin
                if (hp2) hsum_r <= hacc_n;                   // mu*r complete
                else     hacc   <= hacc_n;
            end
        end
    end

endmodule

`default_nettype wire
