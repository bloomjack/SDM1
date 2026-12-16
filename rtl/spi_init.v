// ============================================================================
//  spi_init — AK4499EX 3-wire control master + power-up sequencer, FIXED DUAL-MONO
//
//  Two AK4499EX chips (STME=0, mono), one per channel, share PDN/CCLK/CDTI:
//    chip L (bus A, J4): CSN_A = J3.18 (E1)
//    chip R (bus B, J6): CSN_B = J5.5 (L5)
//  If only one DAC is populated, its CSN is used and the other frame set is
//  harmless (no chip on that CSN); there is no mode strap and no stereo mode.
//
//  Sequence per chip (AK4499EX datasheet, Register Map):
//    PDN low >=600 ns -> high, wait 10 ms        (shared, before both)
//    02H = 0x40  (DSEL[3:0]="0100")
//    01H = 0x00  (SC=0, measurement mode)
//    00H = 0xA0  (MSTBN=1, OSR128, MONO: STME=0, VTSEL=0 = low MCLK threshold, MUTEN=0)
//    wait 100 us
//    00H = 0xA1  (MUTEN=1)
//  Then the same 4 frames for the second chip. done after all 8.
//  (rev G: VTSEL may only change with STBY=1 + MCLK stopped + mute, DS note 19
//   -> kept 0; the +6 dB AK4191 volume is not in this path.)
//  (rev 2026-12-16: MSTBN=1, D7 of 00H.  With MSTBN=0 a MCLK stop > 1 us puts the
//   chip into Standby with Hi-Z outputs (DS Table 10); with MSTBN=1 the state is
//   MUTEN-controlled: Mute keeps the SR DAC on and IOUT = "0" data, no Hi-Z step
//   on the I/V.  DS 9.9(1): after PDN=H, setting MSTBN 0->1 makes the outputs "0"
//   data, not Hi-Z, even without MCLK.)
//  (rev 2026-12-16: warm re-init.  PDN low pulse only on the first power-up
//   (was_locked=0, FF init); after a PLL lock loss / grid change rst goes through
//   state 5: PDN stays high, registers are kept, Mute ("0" data) is held by MUTEN,
//   then the same 4 frames per chip are written again.)
//  Wire: CSN low for 16 bits (addr MSB first, then data), data set while CCLK
//  is low and latched by the DAC on the rising edge. CCLK = clk/(2*HP).
//
//  rev B (verifier, 2026-11-18), checked against AK4499EX datasheet (3-wire mode):
//   * st widened to 3 bits: rev A wrote 2'd4 -> 0 and re-ran the whole sequence
//     (PDN pulse + 4 writes) every ~2.3 ms forever;
//   * PDN low = PDN_LO clk (default 1129 = 10 us @112.896 MHz; datasheet tAPD >= 600 ns,
//     rev A gave 25 clk = 221 ns);
//   * CSN is held low HP clk after the last CCLK fall (tCSH >= 50 ns; rev A: 0 ns);
//   * ph widened to 8 bits (rev A: 4 bits, so HP > 8 hung in the first bit);
//   * CCLK must stay <= 5 MHz (tCCK >= 200 ns): use HP >= 12 at 112.896 MHz (HP=14 -> 4.03 MHz).
// ============================================================================
`default_nettype none

module spi_init #(
    parameter integer HP     = 14,           // CCLK half-period in clk cycles (14 -> 4.03 MHz @112.896)
    parameter integer PDN_LO = 1129,         // PDN low time, clk cycles (>= 600 ns)
    parameter integer PDN_HI = 250000        // wait after PDN high, clk cycles (2.2 ms @112.896)
) (
    input  wire clk,
    input  wire rst,
    output reg  pd_n,
    output reg  cs_n,                        // chip L (J3.18)
    output reg  cs_n_b,                      // chip R (J5.5)
    output reg  cclk,
    output reg  cdti,
    output reg  done
);
    function [15:0] cmdv;
        input [2:0] i;
        begin
            case (i)
                3'd0: cmdv = 16'h0240;       // 02H = 0x40
                3'd1: cmdv = 16'h0100;       // 01H = 0x00
                3'd2: cmdv = 16'h00A0;       // 00H: MSTBN=1, OSR128, MONO (STME=0), VTSEL=0
                3'd3: cmdv = 16'h00A1;       // 00H MUTEN=1 (MSTBN=1 kept)
                default: cmdv = 16'h0000;
            endcase
        end
    endfunction

    localparam integer GAP     = 2*16*HP;     // gap between frames = one 2-byte frame time
    localparam integer GAP_MUTE = 11290;      // 100 us mute pause before the MUTEN write
    localparam integer WARM_WAIT = 11290;     // 100 us after PLL relock before the warm re-init

    reg [2:0]  ci;
    reg [4:0]  bitc;
    reg [7:0]  ph;                           // rev B: was 4 bits -> wrapped for HP > 8 (HP=14 never finished a bit)
    reg [31:0] cnt;
    reg [2:0]  st;                           // rev B: 3 bits (state 4 = done)
    reg [15:0] sh;
    // 2026-12-16: warm re-init. After the first PLL lock this flag stays 1 (it is NOT
    // cleared by rst), so a later rst (PLL lock loss / grid change) does not pulse PDN:
    // the AK4499EX stays powered, its registers are kept and the outputs stay in Mute
    // ("0" data with MSTBN=1) instead of going Hi-Z. Only the first power-up pulses PDN.
    reg was_locked = 1'b0;
    always @(posedge clk) if (!rst) was_locked <= 1'b1;
    wire [2:0]  nidx   = (ci[1:0] == 2'd3) ? 3'd0 : ({1'b0, ci[1:0]} + 3'd1);
    wire [15:0] fcmd   = cmdv(3'd0);
    wire [15:0] nxcmd  = cmdv(nidx);
    wire        cs_sel = ci[2];              // A for ci 0..3, B for ci 4..7
    wire        ncs_sel = (ci >= 3'd3);      // next frame's chip (ci+1 == 4)
    wire        last   = (ci == 3'd7);

    always @(posedge clk) begin
        if (rst) begin
            st <= was_locked ? 3'd5 : 3'd0;      // warm: PDN stays high, frames only
            ci <= 3'd0; bitc <= 5'd0; ph <= 8'd0; cnt <= 32'd0;
            pd_n <= was_locked; cs_n <= 1'b1; cs_n_b <= 1'b1; cclk <= 1'b0; cdti <= 1'b0;
            done <= 1'b0;
            sh <= 16'd0;
        end else begin
            case (st)
            // warm re-init after a PLL relock: PDN high, short settle, then the same frames
            3'd5: begin
                pd_n <= 1'b1; cs_n <= 1'b1; cs_n_b <= 1'b1; cclk <= 1'b0; cdti <= 1'b0;
                if (cnt == WARM_WAIT - 1) begin
                    cnt <= 32'd0; ci <= 3'd0; bitc <= 5'd0; ph <= 8'd0;
                    sh <= fcmd; cs_n <= 1'b0; cs_n_b <= 1'b1; cdti <= fcmd[15];
                    st <= 3'd2;
                end else cnt <= cnt + 32'd1;
            end
            3'd0: begin                                  // PDN low pulse
                pd_n <= 1'b0; cs_n <= 1'b1; cs_n_b <= 1'b1; cclk <= 1'b0;
                if (cnt == PDN_LO - 1) begin cnt <= 32'd0; pd_n <= 1'b1; st <= 3'd1; end
                else cnt <= cnt + 32'd1;
            end
            3'd1: begin                                  // PDN high, wait PDN_HI
                if (cnt == PDN_HI - 1) begin
                    cnt <= 32'd0; ci <= 3'd0; bitc <= 5'd0; ph <= 8'd0;
                    sh <= fcmd; cs_n <= 1'b0; cs_n_b <= 1'b1; cdti <= fcmd[15];
                    st <= 3'd2;
                end else cnt <= cnt + 32'd1;
            end
            3'd2: begin                                  // 16 bits, CSN of the selected chip low
                cs_n <= cs_sel; cs_n_b <= ~cs_sel;
                if (ph < HP - 1) begin
                    ph <= ph + 8'd1;
                    cclk <= 1'b0;
                end else if (ph == HP - 1) begin
                    ph <= ph + 8'd1;
                    cclk <= 1'b1;                        // DAC latches MSB.. on this edge
                end else if (ph < 2 * HP - 1) begin
                    ph <= ph + 8'd1;
                    cclk <= 1'b1;
                end else begin
                    ph <= 8'd0;
                    cclk <= 1'b0;
                    sh   <= {sh[14:0], 1'b0};
                    cdti <= sh[14];
                    if (bitc == 5'd15) begin
                        bitc <= 5'd0;                    // CSN stays low here (tCSH), raised in state 3
                        cnt  <= 32'd0;
                        st   <= 3'd3;
                    end else begin
                        bitc <= bitc + 5'd1;
                    end
                end
            end
            3'd3: begin                                  // CSN hold HP clk, then inter-command gap
                cs_n   <= (!cs_sel && (cnt < HP - 1)) ? 1'b0 : 1'b1;
                cs_n_b <= ( cs_sel && (cnt < HP - 1)) ? 1'b0 : 1'b1;
                cclk <= 1'b0;
                if (cnt == (((ci[1:0] == 2'd2) ? GAP_MUTE : GAP) - 1)) begin
                    cnt <= 32'd0;
                    if (last) begin
                        st <= 3'd4; done <= 1'b1;
                    end else begin
                        ci <= ci + 3'd1;
                        bitc <= 5'd0; ph <= 8'd0;
                        sh   <= nxcmd;
                        cs_n   <= ncs_sel;               // next chip's CSN (A low / B low)
                        cs_n_b <= ~ncs_sel;
                        cdti <= nxcmd[15];
                        st <= 3'd2;
                    end
                end else cnt <= cnt + 32'd1;
            end
            default: begin                               // done: idle high
                cs_n <= 1'b1; cs_n_b <= 1'b1; cclk <= 1'b0; pd_n <= 1'b1; done <= 1'b1;
            end
            endcase
        end
    end

endmodule

`default_nettype wire
