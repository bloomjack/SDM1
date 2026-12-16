// ============================================================================
//  mbd_mclk_out — MBD output stage clocked directly from MCLK (per-DAC buses)
//
//  The serializer (mbd_out) runs in the clk_sys (PLL) domain and hands over one
//  {code_l, code_r} pair per BCK period with code_tog toggling once per period.
//  This stage re-times the pair into the MCLK domain (the raw 22.5792/24.576 MHz
//  generator, also the PLL reference) and drives EVERY MBD pin from MCLK FFs:
//
//      BCK = MCLK / 4  (5.6448 / 6.144 MHz, low 2 MCLK, high 2 MCLK)
//      all 7 data bits + BCK of a bus switch on the SAME MCLK edge (BCK falling);
//      the AK4499EX latches the code on the BCK rising edge 2 MCLK later
//      (setup = 2/MCLK = 88.6 ns @22.5792, 81.4 ns @24.576)
//      bus A (L) and bus B (R) have separate output FFs but the same MCLK edge,
//      so both DACs see synchronous BCK and data.
//
//  code_tog crosses into MCLK through 2 FFs; the pair registers are stable for at
//  least one MCLK before they are sampled. The pair rate is 4 MCLK periods and
//  clk_sys = 5 x MCLK, so the phase is fixed and the latency is constant.
//  rst_25 (PLL lock, clk_sys domain) is synchronised into MCLK the same way; while
//  the PLL is unlocked the pins stay at reset (BCK low, data 0) and the DAC is held
//  by PDN/MUTEN (fade_muten / spi_init).
// ============================================================================
`default_nettype none

module mbd_mclk_out (
    input  wire               mclk,       // raw MCLK pin (PLL reference)
    input  wire               rst_25,     // reset from the clk_sys domain (PLL lock)
    input  wire signed [6:0]  code_l,     // clk_sys-domain pair: bus A = L, bus B = R
    input  wire signed [6:0]  code_r,
    input  wire               code_tog,   // toggles once per BCK period
    output reg                bck_l,
    output reg                bck_r,
    output reg  signed [6:0]  mbd_l,
    output reg  signed [6:0]  mbd_r,
    output reg                mute_force   // 1 = clk_sys stopped (PLL lost): force MUTEN pin low
);
    reg [1:0] rs;
    always @(posedge mclk) rs <= {rs[0], rst_25};
    wire rst = rs[1];

    reg [1:0]        tg;
    reg              tog_seen;
    reg signed [6:0] next_l, next_r;
    reg [1:0]        ph;
    reg [4:0]        wd;

    always @(posedge mclk) begin
        if (rst) begin
            ph <= 2'd0;
            bck_l <= 1'b0; bck_r <= 1'b0;
            mbd_l <= 7'sd0; mbd_r <= 7'sd0;
            tg <= 2'b00; tog_seen <= 1'b0;
            next_l <= 7'sd0; next_r <= 7'sd0;
            wd <= 5'd0; mute_force <= 1'b1;
        end else begin
            tg <= {tg[0], code_tog};
            if (tg[1] != tog_seen) begin
                tog_seen <= tg[1];
                next_l <= code_l;
                next_r <= code_r;
                wd <= 5'd0;                 // clk_sys alive: a pair arrives every 4 MCLK
            end else if (wd != 5'd31) begin
                wd <= wd + 5'd1;
            end
            mute_force <= (wd >= 5'd16);    // ~4 pair periods without activity -> mute
            ph    <= ph + 2'd1;
            bck_l <= (ph >= 2'd2);      // high for ph 2,3 -> falling edge at ph 3->0
            bck_r <= (ph >= 2'd2);
            if (ph == 2'd0) begin       // same MCLK edge as the BCK falling edge
                mbd_l <= next_l;
                mbd_r <= next_r;
            end
        end
    end
endmodule

`default_nettype wire
