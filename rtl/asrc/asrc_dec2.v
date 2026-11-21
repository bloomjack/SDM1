//  asrc_dec2 — stereo 2:1 halfband decimator, RAM-based (hb3s pattern)
//  63-tap halfband, Kaiser beta=9, fc=fs/4: passband 0..0.2*fs flat,
//  stopband 0.3..0.5*fs <= -90 dB, DC gain 1 (sum of coefficients = 2^17).
//  History: 2 banks x 64 x 26 in one BSRAM (1 write port, 1 registered read port).
//  Folded sequential MAC: 32 coefficient steps (~6 clk each) -> ~200 clk per output.
//  Emits every 2nd input word per channel, with an out_ready valid/hold handshake.
`default_nettype none

module asrc_dec2 (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    input  wire               in_ch,
    output reg                out_valid,
    output reg  signed [25:0] out_data,
    output reg                out_ch,
    input  wire               out_ready
);
    // pair coefficients c[s] for taps (s, 62-s); s = 31 is the centre tap (18-bit, /2^17)
    function signed [17:0] coef(input [5:0] s);
        case (s)
            6'd0:  coef = -18'sd1;
            6'd2:  coef =  18'sd7;
            6'd4:  coef = -18'sd23;
            6'd6:  coef =  18'sd55;
            6'd8:  coef = -18'sd115;
            6'd10: coef =  18'sd216;
            6'd12: coef = -18'sd375;
            6'd14: coef =  18'sd617;
            6'd16: coef = -18'sd969;
            6'd18: coef =  18'sd1472;
            6'd20: coef = -18'sd2186;
            6'd22: coef =  18'sd3218;
            6'd24: coef = -18'sd4788;
            6'd26: coef =  18'sd7467;
            6'd28: coef = -18'sd13364;
            6'd30: coef =  18'sd41538;
            6'd31: coef =  18'sd65534;
            default: coef = 18'sd0;
        endcase
    endfunction

    // ---------------- history RAM (SDPB) ----------------
    reg  signed [25:0] mem [0:127];
    reg  signed [25:0] rdq;
    reg         [6:0]  raddr;
    always @(posedge clk) rdq <= mem[raddr];

    reg  [5:0] wp0, wp1;
    reg        ph0, ph1;
    reg  [6:0] cnt0, cnt1;
    reg        pend0, pend1;
    reg  [5:0] base0, base1;

    // ---------------- folded MAC state / datapath (declared before use) ----------------
    localparam [3:0] S_IDLE = 4'd0, S_RA = 4'd1, S_RB = 4'd2, S_SUM = 4'd3,
                     S_P = 4'd4, S_ACC = 4'd5, S_RND = 4'd6, S_EMIT = 4'd7,
                     S_ADD = 4'd8;

    reg  [3:0]  st;
    reg  [5:0]  s;
    reg         ch_m;
    reg  [5:0]  base_m;
    reg  signed [53:0] acc;
    reg  signed [26:0] a_r, s_r;         // sums of two 26-bit samples
    reg  signed [17:0] c_r;               // coefficient is 18-bit: keeps the multiply 27x18
                                          // (27x27 needed a second DSP and pushed pcm_mon
                                          // to LUT logic: Fmax fell to 97 MHz)
    reg  signed [44:0] prod;

    wire [5:0] addrA = base_m - s;              // x[base - s]
    wire [5:0] addrB = base_m + s + 6'd2;       // x[base - (62-s)] (mod 64)
    wire signed [26:0] xs = a_r + rdq;

    wire signed [53:0] ysum = (acc + 54'sd65536) >>> 17;
    wire signed [25:0] ysat = (ysum > 54'sd33554431) ? 26'sd33554431 :
                              (ysum < -54'sd33554432) ? -26'sd33554432 : ysum[25:0];

    wire take0 = (st == S_IDLE) && pend0;
    wire take1 = (st == S_IDLE) && !pend0 && pend1;


    always @(posedge clk) begin
        if (rst) begin
            wp0 <= 6'd0; wp1 <= 6'd0; ph0 <= 1'b0; ph1 <= 1'b0;
            cnt0 <= 7'd0; cnt1 <= 7'd0; pend0 <= 1'b0; pend1 <= 1'b0;
            base0 <= 6'd0; base1 <= 6'd0;
        end else begin
            if (in_valid) begin
                if (in_ch) begin
                    mem[{1'b1, wp1}] <= in_data;
                    wp1 <= wp1 + 6'd1;
                    if (ph1 && cnt1 >= 7'd63) begin pend1 <= 1'b1; base1 <= wp1; end
                    ph1 <= ~ph1;
                    if (cnt1 != 7'd64) cnt1 <= cnt1 + 7'd1;
                end else begin
                    mem[{1'b0, wp0}] <= in_data;
                    wp0 <= wp0 + 6'd1;
                    if (ph0 && cnt0 >= 7'd63) begin pend0 <= 1'b1; base0 <= wp0; end
                    ph0 <= ~ph0;
                    if (cnt0 != 7'd64) cnt0 <= cnt0 + 7'd1;
                end
            end
            if (take0) pend0 <= 1'b0;
            if (take1) pend1 <= 1'b0;
        end
    end

    // ---------------- MAC FSM ----------------
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; s <= 6'd0; ch_m <= 1'b0; base_m <= 6'd0;
            acc <= 54'sd0; a_r <= 27'sd0; s_r <= 27'sd0; c_r <= 18'sd0; prod <= 45'sd0;
            raddr <= 7'd0;
            out_valid <= 1'b0; out_data <= 26'sd0; out_ch <= 1'b0;
        end else begin
            out_valid <= 1'b0;

            case (st)
            S_IDLE: begin
                if (pend0) begin
                    ch_m <= 1'b0; base_m <= base0;
                    acc <= 54'sd0; s <= 6'd0; st <= S_RA;
                end else if (pend1) begin
                    ch_m <= 1'b1; base_m <= base1;
                    acc <= 54'sd0; s <= 6'd0; st <= S_RA;
                end
            end
            // rev C (verifier 2026-11-21): read schedule fixed. The RAM read is registered
            // (rdq = mem[raddr of the previous clock]), so mem[A] is valid in S_SUM, not in
            // S_RB. rev B latched a_r in S_RB = mem[B(s-1)], i.e. it summed x[B(s-1)]+x[A(s)]
            // and took the centre as x[n-32]: right half and centre one input sample late.
            // Effect (RTL, 192k): alias rejection ~6 dB instead of ~90 dB, -1.02 dB at 20 kHz
            // (176.4k: -1.23 dB) - the 'unattributed tilt' measured on hardware. T12 (DC only)
            // cannot see it.
            S_RA: begin raddr <= {ch_m, addrA}; st <= S_RB; end
            S_RB: begin                             // A in flight; issue B (not for centre)
                if (s != 6'd31) raddr <= {ch_m, addrB};
                st <= S_SUM;
            end
            S_SUM: begin                            // rdq = mem[A] = x[base - s]
                a_r <= rdq;
                c_r <= coef(s);
                st  <= S_ADD;
            end
            S_ADD: begin                            // rdq = mem[B] = x[base - 62 + s]
                if (s == 6'd31) s_r <= a_r;         // centre tap
                else            s_r <= xs;          // x[base-s] + x[base+s+2]
                st <= S_P;
            end
            S_P:   begin prod <= c_r * s_r; st <= S_ACC; end
            S_ACC: begin
                acc <= acc + prod;
                if (s == 6'd31) st <= S_RND;
                else begin s <= s + 6'd1; st <= S_RA; end
            end
            S_RND: begin
                out_data <= ysat; out_ch <= ch_m; st <= S_EMIT;
            end
            S_EMIT: begin
                if (out_ready) begin
                    out_valid <= 1'b1;              // 1-clk transfer pulse
                    st <= S_IDLE;
                end
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
