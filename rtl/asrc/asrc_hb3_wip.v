// ============================================================================
//  asrc_hb3 — ASRC halfband stage rev 3: history in RAM (circular, no shift,
//             no reset loop), single MAC with two partial products.
//
//  Same function and port list as asrc_hb rev B, so the verifier's tb/golden
//  apply unchanged:
//    hist[j] = mem[(wp-1-j) mod L], hist[L-1-j] = mem[(wp+j) mod L]
//    even = (sum_j c[j]*(hist[j] + hist[L-1-j]) + 2^25) >>> 26   (gain 1.0)
//    odd  = hist[K-1]  (centre phase),  K = L/2
//  MAC: c*s = c*s_lo + (c*s_hi << 9), s_lo = {9'b0,s[8:0]} (unsigned 18-bit),
//  s_hi = s[26:9]; 5 clocks per folded MAC: read a, read b, low product,
//  high product+accumulate (one 27x18 multiplier).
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
    localparam integer AWL  = (L > 64) ? 7 : (L > 16) ? 5 : 4;   // history address
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    reg signed [25:0] mem [0:L-1];
    reg [AWL-1:0]     wp;                // next write position
    reg [AWL-1:0]     j;                 // folded MAC index
    reg [2:0]         st;                // 0 idle,1 rd-a,2 rd-b,3 lo,4 hi,5 even,6 odd
    reg signed [25:0] a_r, b_r, c_r;
    reg signed [25:0] ev_sat;
    reg signed [53:0] acc;
    reg signed [43:0] p_lo;              // c*s_lo
    integer i;

    // ---- circular addresses: hist[j] and hist[L-1-j] ----
    wire [AWL:0] ia = {1'b0, wp} - {1'b0, j} - 1'b1;              // wp-1-j
    wire [AWL:0] ib = {1'b0, wp} + {1'b0, j};                    // wp+j (mod L)
    wire [AWL:0] io = {1'b0, wp} + L - K;                       // wp-K (mod L)
    wire [AWL-1:0] addrA = (ia[AWL]) ? (ia + L) : ia[AWL-1:0];
    wire [AWL-1:0] addrB = (ib >= L) ? (ib - L) : ib[AWL-1:0];
    wire [AWL-1:0] addrO = (io >= L) ? (io - L) : io[AWL-1:0];

    assign in_ready  = (st == 3'd0);
    assign caddr     = j[AW-1:0];
    assign out_valid = (st == 3'd5) || (st == 3'd6);
    assign out_data  = (st == 3'd5) ? ev_sat : mem[addrO];

    wire signed [26:0]  s     = a_r + b_r;
    wire signed [43:0]  prod_lo = c_r * $signed({18'b0, s[8:0]});
    wire signed [43:0]  prod_hi = c_r * s[26:9];
    wire signed [53:0]  acc_n = acc + {{10{p_lo[43]}}, p_lo}
                                    + ({{16{prod_hi[37]}}, prod_hi[37:0]} <<< 9);
    wire signed [53:0]  shr   = (acc_n + 54'sd33554432) >>> 26;   // includes the last tap
    wire signed [25:0]  satv  = (shr > 54'sd33554431)  ? SMAX :
                                (shr < -54'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= 3'd0; wp <= {AWL{1'b0}}; j <= {AWL{1'b0}};
            acc <= 54'sd0; ev_sat <= 26'sd0;
            a_r <= 26'sd0; b_r <= 26'sd0; c_r <= 26'sd0; p_lo <= 44'sd0;
        end else begin
            case (st)
            3'd0: if (in_valid) begin
                mem[wp] <= in_data;
                wp  <= (wp == L - 1) ? {AWL{1'b0}} : wp + 1'b1;
                j   <= {AWL{1'b0}};
                acc <= 54'sd0;
                st  <= 3'd1;
            end
            3'd1: begin
                a_r <= mem[addrA];
                st  <= 3'd2;
            end
            3'd2: begin
                b_r <= mem[addrB];
                c_r <= coef;
                st  <= 3'd3;
            end
            3'd3: begin
                p_lo <= prod_lo;
                st   <= 3'd4;
            end
            3'd4: begin
                if (j == K - 1) begin
                    if (satv > 26'sd33554431)       ev_sat <= SMAX;
                    else if (satv < -26'sd33554432) ev_sat <= SMIN;
                    else                            ev_sat <= satv;
                    st <= 3'd5;
                end else begin
                    acc <= acc_n;
                    j   <= j + 1'b1;
                    st  <= 3'd1;
                end
            end
            3'd5: if (out_ready) st <= 3'd6;
            3'd6: if (out_ready) st <= 3'd0;
            default: st <= 3'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
