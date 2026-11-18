// ============================================================================
//  mbd_out — AK4499EX MBD serializer, MONO mode (STME = 0)
//  One 7-bit code per BCK period, presented on the rising edge and held for the
//  rest of the period. BCK = clk/(2*HALF), LRCK = BCK/LRCK_BCK (for reference).
//  Codes arrive from the modulator (k_valid, k_ch) through a 512-entry FIFO.
// ============================================================================
`default_nettype none

module mbd_out #(
    parameter integer HALF     = 10,
    parameter integer LRCK_BCK = 128,
    // PHASE = so такт в периоде BCK (0..2*HALF-1), на котором меняется код MBD;
    // BCK поднимается на такте HALF. Допустимые значения: 0..8 и 12..19 (при HALF=10).
    // 0 = по умолчанию (обновление на спаде BCK, setup/hold по 88.6 нс),
    // 10 запрещено (обновление на фронте захвата), 9 — на грани.
    parameter integer PHASE    = 0
) (
    input  wire              clk,
    input  wire              rst,
    input  wire              k_valid,
    input  wire              k_ch,
    input  wire signed [7:0] k_code,
    output wire              k_ready,
    output reg               bck,
    output reg               lrck,
    output reg signed [6:0]  mbd
);
    localparam integer FW = 9;                       // 512 entries
    reg [7:0]  fifo [0:(1 << FW) - 1];
    reg [FW:0] wp, rp;
    wire       full  = ((wp - rp) == (1 << FW));
    wire       empty = (wp == rp);
    assign k_ready = !full;

    reg [15:0] ph;
    wire       slot_end = (ph == (2 * HALF - 1));
    wire       pop      = (ph == PHASE) && !empty;
    reg [6:0]  bitc;

    always @(posedge clk) begin
        if (rst) begin
            wp <= {(FW + 1){1'b0}};
            rp <= {(FW + 1){1'b0}};
        end else begin
            if (k_valid && !full) begin
                fifo[wp[FW - 1:0]] <= {k_ch, k_code[6:0]};
                wp <= wp + 1'b1;
            end
            if (pop) rp <= rp + 1'b1;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            ph <= 16'd0; bitc <= 7'd0; bck <= 1'b0; lrck <= 1'b0; mbd <= 7'sd0;
        end else begin
            ph  <= slot_end ? 16'd0 : ph + 16'd1;
            bck <= (ph >= HALF);
            if (pop) mbd <= fifo[rp[FW - 1:0]][6:0];
            if (slot_end) begin
                if (bitc == (LRCK_BCK / 2 - 1)) begin
                    bitc <= 7'd0;
                    lrck <= ~lrck;
                end else begin
                    bitc <= bitc + 7'd1;
                end
            end
        end
    end

endmodule

`default_nettype wire
