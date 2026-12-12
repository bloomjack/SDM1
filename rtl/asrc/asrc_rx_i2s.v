// ============================================================================
//  asrc_rx_i2s — I2S (Philips) slave receiver, oversampled in the 112.896 MHz domain
//                                                       rev B (verifier, 2026-11-19)
//
//  BCK, LRCK, DIN pass the SAME 3-stage synchroniser, so their relative timing is kept.
//  Stage [0] is the newest sample. BCK rising edge = bck_s[1] & ~bck_s[2] (newer 1,
//  older 0). On every BCK rise LRCK and DIN are taken from the same stage [1]:
//    lr != lr_prev (LRCK seen at the previous rise)  -> this rise is bit 0 of a new slot
//                                                        (Philips 1-bit delay: dummy bit)
//    bits 1..24                                       -> data MSB first
//    at bit 24                                        -> sample_valid, sample_ch = lr
//  The slot length does not matter (>= 25 BCK per slot: 32/24 both fine), so the
//  window is always aligned to the LRCK edge of the slot the data belongs to.
//
//  frame / ts: one pulse per stereo pair, on the cycle the R sample completes (the
//  pair is then complete and can be pushed into the cascade). ts = tcnt at that cycle.
//  A pair is reported only if its L slot was received completely after reset; the first
//  BCK rise after reset only learns LRCK (start mid-slot -> no false boundary).
//  slot_err (sticky): a slot ended before 25 BCK.
//  Requirements: BCK high/low >= 3 clk (real: ~18 clk at 3.07 MHz); DIN/LRCK change on
//  the BCK falling edge (I2S standard).
//
//  rev B vs Kilo WIP: the WIP "bck_rise = bck_s[3] & ~bck_s[2]" was the FALLING edge
//  (bit [3] is the oldest), the 32-rise counter was free-running between LRCK edges, and
//  the WIP tb drove BCK = clk/2 with DIN changing on the rising edge (not a valid regime
//  for an oversampling receiver).
// ============================================================================
`default_nettype none

module asrc_rx_i2s #(
    parameter integer DEGLITCH = 0      // 1 = 3-clk stable filter on BCK/LRCK/DIN
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               bck_i,
    input  wire               lrck_i,
    input  wire               din_i,
    output reg  signed [25:0] sample,
    output reg                sample_valid,
    output reg                sample_ch,      // 0 = L, 1 = R
    output reg                frame,          // pair complete (after R)
    output reg  [39:0]        ts,
    output reg                slot_err
);
    // Optional input conditioning (debug builds only; DEGLITCH=0 in the release):
    // require 3 consecutive equal clk25 samples before accepting a level change. This
    // rejects the 1-2 cycle crosstalk spikes that the fast MBD taps can inject into
    // LRCK, while preserving the BCK/LRCK/DIN relative timing (same filter on all three).
    wire bck_c, lrck_c, din_c;
    generate if (DEGLITCH == 0) begin : g_nodg
        assign bck_c = bck_i; assign lrck_c = lrck_i; assign din_c = din_i;
    end else begin : g_dg
        reg [2:0] bs, ls, ds;
        reg       bf, lf, df;
        always @(posedge clk) begin
            if (rst) begin bs <= 3'd0; ls <= 3'd0; ds <= 3'd0; bf <= 1'b0; lf <= 1'b0; df <= 1'b0; end
            else begin
                bs <= {bs[1:0], bck_i}; ls <= {ls[1:0], lrck_i}; ds <= {ds[1:0], din_i};
                if ((bs[2] == bs[1]) && (bs[1] == bs[0])) bf <= bs[0];
                if ((ls[2] == ls[1]) && (ls[1] == ls[0])) lf <= ls[0];
                if ((ds[2] == ds[1]) && (ds[1] == ds[0])) df <= ds[0];
            end
        end
        assign bck_c = bf; assign lrck_c = lf; assign din_c = df;
    end endgenerate
    reg [2:0] bck_s, lrck_s, din_s;
    always @(posedge clk) begin
        if (rst) begin
            bck_s <= 3'd0; lrck_s <= 3'd0; din_s <= 3'd0;
        end else begin
            bck_s  <= {bck_s[1:0],  bck_c};
            lrck_s <= {lrck_s[1:0], lrck_c};
            din_s  <= {din_s[1:0],  din_c};
        end
    end
    wire rise = bck_s[1] & ~bck_s[2];
    wire lr   = lrck_s[1];
    wire dat  = din_s[1];

    reg [39:0] tcnt;
    reg [5:0]  bitc;
    reg        lr_prev, synced, got_l, seen;
    reg [23:0] sh;

    always @(posedge clk) begin
        if (rst) begin
            tcnt <= 40'd0; bitc <= 6'd63; lr_prev <= 1'b0; synced <= 1'b0; got_l <= 1'b0; seen <= 1'b0;
            sh <= 24'd0; sample <= 26'sd0; sample_valid <= 1'b0; sample_ch <= 1'b0;
            frame <= 1'b0; ts <= 40'd0; slot_err <= 1'b0;
        end else begin
            tcnt <= tcnt + 40'd1;
            sample_valid <= 1'b0;
            frame <= 1'b0;
            if (rise) begin
                lr_prev <= lr;
                seen    <= 1'b1;
                if (!seen) begin
                    // first rise after reset: only learn LRCK (we may be mid-slot)
                end else if (lr != lr_prev) begin                     // bit 0 (dummy) of a new slot
                    if (synced && bitc < 6'd15) slot_err <= 1'b1;   // < 15 data bits = error
                    // short slot (16..23 bit words, e.g. 16-bit I2S = 32 BCK/frame):
                    // the word was not emitted at bit 24 -> emit now, left-justified
                    if (synced && bitc >= 6'd15 && bitc < 6'd24) begin
                        case (bitc)
                            6'd15: sample <= {sh[14:0], 9'd0, 2'b00};
                            6'd16: sample <= {sh[15:0], 8'd0, 2'b00};
                            6'd17: sample <= {sh[16:0], 7'd0, 2'b00};
                            6'd18: sample <= {sh[17:0], 6'd0, 2'b00};
                            6'd19: sample <= {sh[18:0], 5'd0, 2'b00};
                            6'd20: sample <= {sh[19:0], 4'd0, 2'b00};
                            6'd21: sample <= {sh[20:0], 3'd0, 2'b00};
                            6'd22: sample <= {sh[21:0], 2'd0, 2'b00};
                            default: sample <= {sh[22:0], 1'b0, 2'b00};
                        endcase
                        sample_valid <= 1'b1;
                        sample_ch    <= ~lr;                    // slot that just ended
                        if (lr) got_l <= 1'b1;                  // ended L -> got L
                        else if (got_l) begin
                            frame <= 1'b1;
                            ts    <= tcnt;
                            got_l <= 1'b0;
                        end
                    end
                    synced <= 1'b1;
                    bitc   <= 6'd0;
                    if (!lr) got_l <= 1'b0;                  // new L slot: pair restarts
                end else if (bitc != 6'd63) begin
                    if (bitc <= 6'd23) sh <= {sh[22:0], dat};
                    bitc <= bitc + 6'd1;
                    if (bitc == 6'd23 && synced) begin       // 24th data bit just shifted in
                        sample       <= {sh[22:0], dat, 2'b00};
                        sample_valid <= 1'b1;
                        sample_ch    <= lr;
                        if (!lr) got_l <= 1'b1;
                        else if (got_l) begin
                            frame <= 1'b1;
                            ts    <= tcnt;
                            got_l <= 1'b0;
                        end
                    end
                end
            end
        end
    end

endmodule

`default_nettype wire
