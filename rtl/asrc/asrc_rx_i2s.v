// ============================================================================
//  asrc_rx_i2s — I2S receiver in the 112.896 MHz domain (no second clock domain)
//
//  BCK/LRCK/DIN are oversampled with identical 2-FF synchronisers (RESP §1.1:
//  at 192 kHz BCK = 12.288 MHz -> 9.2 clocks per BCK period). DIN is taken on the
//  rising edge of the *synchronised* BCK, MSB-first after the LRCK edge (Philips).
//
//  Outputs one 24-bit sample per channel half-frame with its tag, a 1-clk `frame`
//  pulse per input frame (LRCK edge) for asrc_pd/asrc_servo, and the frame
//  timestamp from a free-running 40-bit counter.
// ============================================================================
`default_nettype none

module asrc_rx_i2s (
    input  wire               clk,
    input  wire               rst,
    input  wire               bck_i,
    input  wire               lrck_i,
    input  wire               din_i,
    output reg  signed [25:0] sample,        // Q1.23 -> upper 26 bits of the 32-bit slot
    output reg                sample_valid,
    output reg                sample_ch,
    output reg                frame,         // 1 clk per input frame (LRCK edge)
    output reg  [39:0]        ts             // timestamp of that edge
);
    // synchronisers
    reg [3:0] bck_s;               // 4 stages: rise detected one clk after the LRCK edge
    reg [3:0] lrck_s;              // same depth as BCK: identical latency
    reg [2:0] din_s;
    always @(posedge clk) begin
        if (rst) begin bck_s <= 3'd0; lrck_s <= 3'd0; din_s <= 3'd0; end
        else begin
            bck_s  <= {bck_s[2:0],  bck_i};
            lrck_s <= {lrck_s[2:0], lrck_i};
            din_s  <= {din_s[1:0],  din_i};
        end
    end
    wire bck_rise = bck_s[3] & ~bck_s[2];
    wire lrck_e   = lrck_s[3] ^ lrck_s[2];      // any edge -> half-frame start (bit counter)
    wire frame_e  = lrck_s[3] & ~lrck_s[2];     // L->R edge -> one pulse per input frame

    reg [39:0] tcnt;
    reg [5:0]  bitc;
    reg [31:0] sh;
    reg        lrck_q;

    always @(posedge clk) begin
        if (rst) begin
            tcnt <= 40'd0; bitc <= 6'd0; sh <= 32'd0; lrck_q <= 1'b0;
            sample <= 26'sd0;
            frame <= 1'b0; ts <= 40'd0;
        end else begin
            tcnt <= tcnt + 40'd1;
            frame <= 1'b0;
            sample_valid <= 1'b0;
            lrck_q <= lrck_s[3];
            if (lrck_e) begin
                bitc <= 6'd0;
            end
            // a BCK rise coincident with the LRCK edge is bit 0 of the new slot
            if (frame_e) begin
                frame <= 1'b1;                 // one pulse per frame (L+R)
                ts    <= tcnt;
            end
            if (bck_rise) begin
                sh <= {sh[30:0], din_s[2]};
                if (lrck_e) begin
                    bitc <= 6'd1;
                end else if (bitc == 6'd31) begin
                    // 32-bit slot done: 24 MSBs are the sample (after 1-bit delay the
                    // first bit is the previous frame's LSB, so use sh[30:7] carefully)
                    sample       <= {sh[30:7], 2'b00};        // 24-bit Q1.23 -> 26-bit Q1.25 (measured slot phase)
                    sample_valid <= 1'b1;
                    sample_ch    <= lrck_q;
                    bitc         <= 6'd0;
                end else begin
                    bitc <= bitc + 6'd1;
                end
            end
        end
    end

endmodule

`default_nettype wire
