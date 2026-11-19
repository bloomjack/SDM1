// ============================================================================
//  asrc_rx_i2s — I2S receiver in the 112.896 MHz domain (single clock domain)
//
//  BCK/LRCK/DIN oversampled with the SAME 4-stage depth (so the LRCK edge and the
//  first BCK rise of a slot keep a deterministic order: the edge is seen one clock
//  earlier). DIN is captured on the synchronised BCK rise; a rise coincident with
//  the LRCK edge is bit 0 of the new slot.
//
//  Measured slot phase (tb_rx): with the edge/rise handling above the 32-bit window
//  starts one BCK early, so the 24 data bits sit in sh[29:6]  (verified: sh =
//  0x3FFF0600 = 0xFFFC18 << 6 for a -1000 sample).
//
//  Outputs: one 24-bit sample per half-frame (Q1.23 -> Q1.25, i.e. <<2), its
//  channel tag (slot_ch latched at the LRCK edge), a 1-clk frame pulse per frame
//  (L->R edge) and the frame timestamp for asrc_pd/asrc_servo.
// ============================================================================
`default_nettype none

module asrc_rx_i2s (
    input  wire               clk,
    input  wire               rst,
    input  wire               bck_i,
    input  wire               lrck_i,
    input  wire               din_i,
    output reg  signed [25:0] sample,
    output reg                sample_valid,
    output reg                sample_ch,
    output reg                frame,
    output reg  [39:0]        ts
);
    reg [3:0] bck_s, lrck_s;
    reg [2:0] din_s;
    always @(posedge clk) begin
        if (rst) begin
            bck_s <= 4'd0; lrck_s <= 4'd0; din_s <= 3'd0;
        end else begin
            bck_s  <= {bck_s[2:0],  bck_i};
            lrck_s <= {lrck_s[2:0], lrck_i};
            din_s  <= {din_s[1:0],  din_i};
        end
    end

    wire bck_rise = bck_s[3] & ~bck_s[2];
    wire lrck_e   = lrck_s[3] ^ lrck_s[2];
    wire frame_e  = lrck_s[3] & ~lrck_s[2];

    reg [39:0] tcnt;
    reg [5:0]  bitc;
    reg [31:0] sh;
    reg        slot_ch;

    always @(posedge clk) begin
        if (rst) begin
            tcnt <= 40'd0; bitc <= 6'd0; sh <= 32'd0; slot_ch <= 1'b0;
            sample <= 26'sd0; sample_valid <= 1'b0; sample_ch <= 1'b0;
            frame <= 1'b0; ts <= 40'd0;
        end else begin
            tcnt  <= tcnt + 40'd1;
            frame <= 1'b0;
            sample_valid <= 1'b0;
            if (lrck_e) begin
                bitc    <= 6'd0;
                slot_ch <= lrck_s[3];        // channel of the slot starting now
            end
            if (frame_e) begin
                frame <= 1'b1;
                ts    <= tcnt;
            end
            if (bck_rise) begin
                sh <= {sh[30:0], din_s[2]};
                if (lrck_e) begin
                    bitc <= 6'd1;            // this rise is bit 0 of the new slot
                end else if (bitc == 6'd31) begin
                    sample       <= {sh[29:6], 2'b00};   // measured slot phase
                    sample_valid <= 1'b1;
                    sample_ch    <= slot_ch;
                    bitc         <= 6'd0;
                end else begin
                    bitc <= bitc + 6'd1;
                end
            end
        end
    end

endmodule

`default_nettype wire
