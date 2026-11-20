// ============================================================================
//  mbd_out — AK4499EX MBD serializer, MONO mode (STME = 0)
//  One 7-bit code per BCK period, presented on the rising edge and held for the
//  rest of the period. BCK = clk/(2*HALF), LRCK = BCK/LRCK_BCK (for reference).
//  Codes arrive from the modulator (k_valid, k_ch) through a 512-entry FIFO.
//
//  PHASE = clk25 cycle inside the BCK period where the code changes (0..2*HALF-1);
//  BCK rises at HALF. Allowed for HALF=10: 0..8 and 12..19 (10 = data changes on
//  the capture edge - forbidden, 9 - marginal).
//
//  Note: a final IOB register on BCK+data (REQ-IO-4) is intentionally NOT here.
//  It is only useful on the target board (pin-to-pin skew / IOB packing) and costs
//  ~2.5 % Fmax on the dock build; when added, BCK must be delayed by the same
//  register or the PHASE <-> pin phase mapping must be recomputed.
// ============================================================================
`default_nettype none

module mbd_out #(
    parameter integer HALF     = 10,
    parameter integer LRCK_BCK = 128,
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
    output reg signed [6:0]  mbd,
    output reg               ovf            // a code was refused (FIFO full) - sticky
);
    localparam integer FW = 9;                       // 512 entries
    reg [7:0]  fifo [0:(1 << FW) - 1];
    reg [FW:0] wp, rp;
    wire       full  = ((wp - rp) == (1 << FW));
    wire       empty = (wp == rp);
    assign k_ready = !full;

    reg [15:0] ph;
    wire       slot_end = (ph == (2 * HALF - 1));
    // free-running registered read of the FIFO tail: the RAM->output path
    // becomes RAM -> nx -> mbd (two registered hops); rp is stable inside a slot
    reg [FW-1:0] raddr;
    reg [7:0]    nx;
    wire         pop = (ph == PHASE) && !empty;
    reg [6:0]  bitc;

    always @(posedge clk) begin
        if (rst) begin
            wp <= {(FW + 1){1'b0}};
            rp <= {(FW + 1){1'b0}};
            raddr <= {(FW){1'b0}};
            nx <= 8'd0;
            ovf <= 1'b0;
        end else begin
            if (k_valid && !full) begin
                fifo[wp[FW - 1:0]] <= {k_ch, k_code[6:0]};
                wp <= wp + 1'b1;
            end else if (k_valid && full) begin
                ovf <= 1'b1;                  // the producer outran the serializer
            end
            raddr <= rp[FW - 1:0];
            nx    <= fifo[raddr];
            if (pop) rp <= rp + 1'b1;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            ph <= 16'd0; bitc <= 7'd0; bck <= 1'b0; lrck <= 1'b0; mbd <= 7'sd0;
        end else begin
            ph  <= slot_end ? 16'd0 : ph + 16'd1;
            bck <= (ph >= HALF);
            if (pop) mbd <= nx[6:0];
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
