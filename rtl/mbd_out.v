// ============================================================================
//  mbd_out — AK4499EX MBD serializer, FIXED DUAL-MONO (STME=0)
//
//  Two mono chips, one per channel:
//    bus A (L): BCK_A + L1..L7   -> J4.5..12
//    bus B (R): BCK_R + R1..R7   -> J6.5..12
//  Each bus carries one 7-bit code per BCK period; the code changes on the falling
//  BCK edge (PHASE=0) and is held for the whole period, so the DAC latches it on
//  the rising edge with ~88.6 ns setup. BCK = clk/(2*HALF) = 5.6448 MHz.
//
//  There is no stereo DDR mode and no mode strap: if only one DAC is populated
//  (mono build), it uses bus A (L) and the right chip's bus/CSN stay unused.
//  The SPI byte is always MONO 0x20/0x21 for both chips (see spi_init.v).
//
//  Codes arrive from the modulator as a tagged stream (k_valid/k_ch/k_code):
//  the two SDM cores emit L,R,L,R at 2 codes per BCK period. The pair is consumed
//  atomically (L at PHASE, R at PHASE+3 = 3-cycle registered FIFO read latency);
//  a short FIFO at startup shifts the pair start, never swaps the channels.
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
    output wire              bck_b,          // same waveform, separate pin for bus B
    output reg               lrck,
    output reg signed [6:0]  mbd,            // bus A: L
    output reg signed [6:0]  mbd_b,          // bus B: R
    output reg               code_tog,       // toggles once per BCK period (for the MCLK output stage)
    output reg               ovf            // 1-clk event: a code was refused (FIFO full)
);
    localparam integer FW   = 9;                       // 512 entries
    localparam integer PH_R2 = PHASE + 3;              // R after the 3-cycle read latency

    reg [7:0]  fifo [0:(1 << FW) - 1];
    reg [FW:0] wp, rp;
    wire       full  = ((wp - rp) == (1 << FW));
    assign k_ready = !full;
    wire [FW:0] cnt = wp - rp;

    reg [15:0] ph;
    wire       slot_end = (ph == (2 * HALF - 1));
    // free-running registered read of the FIFO tail: the RAM->output path
    // becomes RAM -> nx -> mbd (two registered hops); rp is stable inside a slot
    reg [FW-1:0] raddr;
    reg [7:0]    nx;
    reg          l_ok;                         // L was popped this period
    wire         pop_l = (ph == PHASE) && (cnt >= 2);
    wire         pop_r = (ph == PH_R2) && l_ok && (cnt >= 1);
    wire         pop   = pop_l | pop_r;
    reg [6:0]  bitc;

    always @(posedge clk) begin
        if (rst) begin
            wp <= {(FW + 1){1'b0}};
            rp <= {(FW + 1){1'b0}};
            raddr <= {FW{1'b0}};
            nx <= 8'd0;
            l_ok <= 1'b0;
            ovf <= 1'b0;
        end else begin
            ovf <= 1'b0;                      // 1-clk event: fault_agg holds kill for
                                              // KILL_HOLD and latches the history in src,
                                              // so a single dropped code cannot mute forever
            if (k_valid) begin
                if (!full) begin
                    fifo[wp[FW - 1:0]] <= {k_ch, k_code[6:0]};
                    wp <= wp + 1'b1;
                end else begin
                    ovf <= 1'b1;              // the producer outran the serializer
                end
            end
            raddr <= rp[FW - 1:0];
            nx    <= fifo[raddr];
            if (ph == PHASE) l_ok <= pop_l;
            if (pop) rp <= rp + 1'b1;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            ph <= 16'd0; bitc <= 7'd0; bck <= 1'b0; lrck <= 1'b0;
            mbd <= 7'sd0; mbd_b <= 7'sd0; code_tog <= 1'b0;
        end else begin
            ph  <= slot_end ? 16'd0 : ph + 16'd1;
            bck <= (ph >= HALF);
            if (pop_l) mbd   <= nx[6:0];       // bus A: L
            if (pop_r) mbd_b <= nx[6:0];       // bus B: R
            if (ph == PHASE) code_tog <= ~code_tog;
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

    assign bck_b = bck;                        // bus B clock: same register

endmodule

`default_nettype wire
