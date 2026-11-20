// ============================================================================
//  cic128 — CIC decimator: 7-bit modulator stream -> 24-bit PCM at fs
//  N integrators at the modulator rate, decimate by R, N combs at fs.
//  The CIC gain R^N is removed and the result is scaled so that a full-scale
//  modulator code (63) maps to ~+16 bits (about -2 dBFS), then clamped to 24 bit.
//
//  Pipelined for 112.896 MHz: one 48-bit adder per clock.
//    st=0 : idle, latch k, detect the decimation boundary
//    st=1 : N=4 phases, integrators UNROLLED (one adder per register) so that no
//           48-bit operand mux sits in the adder path
//    st=2 : N phases, comb chain updated in order (operand pre-registered)
//    st=3 : round, scale, clamp -> pcm
//  N is fixed at 4 (this build); arithmetic order is bit-exact with the model.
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
    // CIC gain growth is N*log2(R). It used to be hard-coded for R=128 (28 bits), which
    // would make the output 8 bits louder for R=32 and clip. Keep the formula so the
    // parameter is safe to change when the PCM5102A path moves to CIC32 + halfbands.
    localparam integer LOG2R = $clog2(R);
    localparam integer GROW = (N == 1) ? LOG2R : (N == 2) ? 2 * LOG2R :
                              (N == 3) ? 3 * LOG2R : (N == 4) ? 4 * LOG2R : 5 * LOG2R;
    localparam integer SH   = GROW - OS;             // bits to drop after the combs

    reg signed [47:0] integ0, integ1, integ2, integ3;
    reg signed [47:0] prev [0:N-1];
    reg [7:0]  dcnt;
    reg [1:0]  st;
    reg [2:0]  ph;
    reg signed [47:0] kq;
    reg signed [47:0] d;
    reg               bnd;
    reg signed [47:0] pv;
    reg               cq;
    integer i;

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
            pcm <= 24'sd0;
            pcm_stb <= 1'b0;
            integ0 <= 48'sd0; integ1 <= 48'sd0; integ2 <= 48'sd0; integ3 <= 48'sd0;
            for (i = 0; i < N; i = i + 1) prev[i] <= 48'sd0;
        end else begin
            pcm_stb <= 1'b0;
            case (st)
            2'd0: begin
                if (k_stb) begin
                    kq  <= {{41{k[6]}}, k};
                    bnd <= (dcnt == (R - 1));
                    dcnt <= (dcnt == (R - 1)) ? 8'd0 : dcnt + 8'd1;
                    ph  <= 3'd0;
                    st  <= 2'd1;
                end
            end
            2'd1: begin
                // one adder per integrator; ph only selects which register is enabled
                case (ph)
                3'd0: integ0 <= integ0 + kq;
                3'd1: integ1 <= integ1 + integ0;
                3'd2: integ2 <= integ2 + integ1;
                3'd3: integ3 <= integ3 + integ2;
                default: ;
                endcase
                if (ph == 3'd3) begin
                    if (bnd) begin
                        d  <= integ3 + integ2;
                        ph <= 3'd0;
                        cq <= 1'b0;
                        st <= 2'd2;
                    end else begin
                        st <= 2'd0;
                    end
                end else begin
                    ph <= ph + 3'd1;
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
