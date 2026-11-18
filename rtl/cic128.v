// ============================================================================
//  cic128 — CIC decimator: 7-bit modulator stream -> 24-bit PCM at fs
//  N integrators at the modulator rate, decimate by R, N combs at fs.
//  The CIC gain R^N is removed and the result is scaled so that a full-scale
//  modulator code (63) maps to ~+16 bits (about -2 dBFS), then clamped to 24 bit.
//
//  Pipelined for 112.896 MHz: one 48-bit adder per clock.
//    st=0 : idle, latch k, detect the decimation boundary
//    st=1 : N phases, integrator chain updated in order (bit-exact)
//    st=2 : N phases, comb chain updated in order (bit-exact)
//    st=3 : round, scale, clamp -> pcm
// ============================================================================
`default_nettype none

module cic128 #(
    parameter integer N  = 4,
    parameter integer R  = 128,
    parameter integer OS = 16           // extra output scaling bits (LSBs kept)
) (
    input  wire              clk,
    input  wire              rst,
    input  wire signed [6:0] k,
    input  wire              k_stb,
    output reg signed [23:0] pcm,
    output reg               pcm_stb
);
    localparam integer GROW = (N == 1) ? 7 : (N == 2) ? 14 : (N == 3) ? 21 : (N == 4) ? 28 : 35;
    localparam integer SH   = GROW - OS;             // bits to drop after the combs

    reg signed [47:0] integ [0:N-1];
    reg signed [47:0] prev  [0:N-1];
    reg [7:0]  dcnt;
    reg [1:0]  st;
    reg [2:0]  ph;
    reg signed [47:0] kq;
    reg signed [47:0] d, pv;
    reg               cq;
    reg               bnd;
    integer i;

    // ---------------- integrators: mux then add, two clocks per stage ----------------
    reg signed [47:0] ka;
    reg               iq;
    wire signed [47:0] ka_in = (ph == 3'd0) ? kq : integ[ph-1];
    wire signed [47:0] int_sum = integ[ph] + ka;

    // ---------------- combs: mux then subtract, two clocks per stage ----------------
    wire signed [47:0] comb_sub = d - pv;

    // ---------------- scale ----------------
    wire signed [47:0] rnd   = d + (48'sd1 << (SH - 1));
    wire signed [47:0] sh    = rnd >>> SH;
    wire signed [23:0] pcm_c = (sh > 48'sd8388607)  ? 24'sd8388607 :
                               (sh < -48'sd8388608) ? -24'sd8388608 : sh[23:0];

    always @(posedge clk) begin
        if (rst) begin
            dcnt <= 8'd0;
            st <= 2'd0; ph <= 3'd0;
            kq <= 48'sd0; d <= 48'sd0; bnd <= 1'b0; pv <= 48'sd0; cq <= 1'b0;
            ka <= 48'sd0; iq <= 1'b0;
            pcm <= 24'sd0;
            pcm_stb <= 1'b0;
            for (i = 0; i < N; i = i + 1) begin
                integ[i] <= 48'sd0;
                prev[i]  <= 48'sd0;
            end
        end else begin
            pcm_stb <= 1'b0;
            case (st)
            2'd0: begin
                if (k_stb) begin
                    kq  <= {{41{k[6]}}, k};
                    bnd <= (dcnt == (R - 1));
                    dcnt <= (dcnt == (R - 1)) ? 8'd0 : dcnt + 8'd1;
                    ph  <= 3'd0;
                    iq  <= 1'b0;
                    st  <= 2'd1;
                end
            end
            2'd1: begin
                if (!iq) begin
                    ka <= ka_in;
                    iq <= 1'b1;
                end else begin
                    integ[ph] <= int_sum;
                    iq <= 1'b0;
                    if (ph == N - 1) begin
                        if (bnd) begin
                            d  <= int_sum;
                            ph <= 3'd0;
                            st <= 2'd2;
                        end else begin
                            st <= 2'd0;
                        end
                    end else begin
                        ph <= ph + 3'd1;
                    end
                end
            end
            2'd2: begin
                if (!cq) begin
                    pv <= prev[ph];
                    cq <= 1'b1;
                end else begin
                    d        <= comb_sub;
                    prev[ph] <= d;
                    cq       <= 1'b0;
                    if (ph == N - 1) begin
                        ph <= 3'd0;
                        st <= 2'd3;
                    end else begin
                        ph <= ph + 3'd1;
                    end
                end
            end
            2'd3: begin
                pcm <= pcm_c;
                pcm_stb <= 1'b1;
                st <= 2'd0;
            end
            endcase
        end
    end

endmodule

`default_nettype wire
