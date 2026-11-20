//  asrc_dec2 — stereo 2:1 halfband decimator (input front-end for 176.4/192k)
//  63-tap halfband, Kaiser beta=9, fc=fs/4: passband 0..0.2*fs flat,
//  stopband 0.3..0.5*fs <= -90 dB, DC gain 1 (sum of coefficients = 2^17).
//  Consumes EVERY input word (both channels); emits every 2nd word per channel.
//  Not performance critical: input <= 384k words/s, MAC = 32 clocks per output.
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
    // pair coefficients c[s] for taps (s, 62-s); s = 31 is the centre tap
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

    reg signed [25:0] h0 [0:63];
    reg signed [25:0] h1 [0:63];
    reg [5:0]  wp0, wp1;
    reg        ph0, ph1;
    reg [6:0]  cnt0, cnt1;
    reg        pend0, pend1;
    reg [5:0]  base0, base1;

    reg [1:0]  ms;
    reg [5:0]  s;
    reg [8:0]  cool;                // output pacing: >= 300 clk between words
    reg        ch_m;
    reg [5:0]  base_m;
    reg signed [56:0] acc;
    reg signed [25:0] rr;

    wire signed [25:0] xa = ch_m ? h1[(base_m - s) & 6'h3F] : h0[(base_m - s) & 6'h3F];
    wire signed [25:0] xb = ch_m ? h1[(base_m + s + 6'd2) & 6'h3F] : h0[(base_m + s + 6'd2) & 6'h3F];
    wire signed [26:0] xs = xa + xb;
    wire signed [44:0] prod = coef(s) * (s == 6'd31 ? xa : xs);
    wire signed [56:0] ysum = (acc + 57'sd65536) >>> 17;
    wire signed [25:0] ysat = (ysum > 57'sd33554431) ? 26'sd33554431 :
                              (ysum < -57'sd33554432) ? -26'sd33554432 : ysum[25:0];

    always @(posedge clk) begin
        if (rst) begin
            wp0 <= 6'd0; wp1 <= 6'd0; ph0 <= 1'b0; ph1 <= 1'b0;
            cnt0 <= 7'd0; cnt1 <= 7'd0; pend0 <= 1'b0; pend1 <= 1'b0;
            base0 <= 6'd0; base1 <= 6'd0;
            ms <= 2'd0; s <= 6'd0; ch_m <= 1'b0; base_m <= 6'd0; cool <= 9'd0;
            acc <= 57'sd0; rr <= 26'sd0;
            out_valid <= 1'b0; out_data <= 26'sd0; out_ch <= 1'b0;
        end else begin
            out_valid <= 1'b0;

            if (in_valid) begin
                if (in_ch) begin
                    h1[wp1] <= in_data;
                    wp1 <= wp1 + 6'd1;
                    if (ph1 && cnt1 >= 7'd63) begin
                        pend1 <= 1'b1; base1 <= wp1;
                    end
                    ph1 <= ~ph1;
                    if (cnt1 != 7'd64) cnt1 <= cnt1 + 7'd1;
                end else begin
                    h0[wp0] <= in_data;
                    wp0 <= wp0 + 6'd1;
                    if (ph0 && cnt0 >= 7'd63) begin
                        pend0 <= 1'b1; base0 <= wp0;
                    end
                    ph0 <= ~ph0;
                    if (cnt0 != 7'd64) cnt0 <= cnt0 + 7'd1;
                end
            end

            case (ms)
            2'd0: begin
                if (cool != 9'd0) begin
                    cool <= cool - 9'd1;
                end else if (pend0) begin
                    pend0 <= 1'b0; ch_m <= 1'b0; base_m <= base0;
                    acc <= 57'sd0; s <= 6'd0; ms <= 2'd1;
                end else if (pend1) begin
                    pend1 <= 1'b0; ch_m <= 1'b1; base_m <= base1;
                    acc <= 57'sd0; s <= 6'd0; ms <= 2'd1;
                end
            end
            2'd1: begin
                acc <= acc + prod;
                if (s == 6'd31) ms <= 2'd2;
                else s <= s + 6'd1;
            end
            2'd2: begin
                out_data <= ysat;
                out_ch   <= ch_m;
                out_valid <= 1'b1;
                ms <= 2'd3;
            end
            2'd3: begin                       // hold the word until accepted
                if (out_ready) begin
                    out_valid <= 1'b0;
                    cool <= 9'd300;
                    ms <= 2'd0;
                end else out_valid <= 1'b1;
            end
            default: ms <= 2'd0;
            endcase
        end
    end
endmodule

`default_nettype wire
