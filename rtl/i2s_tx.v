// ============================================================================
//  i2s_tx — I2S master transmitter (Philips, 24-bit in 32-bit slots)
//  BCK period = DIV clk cycles, LRCK = BCK/64.
//  The PCM pair is latched on pcm_stb into `next` and installed at the frame
//  boundary; data changes on BCK falling edges (receiver latches on rising).
// ============================================================================
`default_nettype none

module i2s_tx #(
    parameter integer DIV = 32
) (
    input  wire               clk,
    input  wire               rst,
    input  wire signed [23:0] pcm_l,
    input  wire signed [23:0] pcm_r,
    input  wire               pcm_stb,
    output reg                bck,
    output reg                lrck,
    output reg                sdout
);
    reg [6:0]  ph;
    reg [5:0]  bitc;
    reg [63:0] sr;
    reg [63:0] next;

    always @(posedge clk) begin
        if (rst) begin
            ph <= 7'd0; bitc <= 6'd0; bck <= 1'b0; lrck <= 1'b0;
            sdout <= 1'b0; sr <= 64'd0; next <= 64'd0;
        end else begin
            if (pcm_stb)
                next <= {pcm_l, 8'b0, pcm_r, 8'b0};      // no explicit dummy: the sdout register gives the 1-BCK delay

            if (ph == (DIV / 2 - 1)) begin
                ph  <= 7'd0;
                bck <= ~bck;
                if (bck) begin                       // BCK falls on this edge
                    sdout <= sr[63];
                    if (bitc == 6'd63) begin
                        bitc <= 6'd0;
                        sr   <= next;
                        lrck <= 1'b0;
                    end else begin
                        bitc <= bitc + 6'd1;
                        sr   <= {sr[62:0], 1'b0};
                        lrck <= (bitc + 6'd1) >= 6'd32;
                    end
                end
            end else begin
                ph <= ph + 7'd1;
            end
        end
    end

endmodule

`default_nettype wire
