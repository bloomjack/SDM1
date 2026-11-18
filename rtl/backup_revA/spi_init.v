// ============================================================================
//  spi_init — AK4499EX 3-wire control master + power-up sequencer
//
//  Sequence (AK4499EX datasheet, Register Map):
//    PDN low >=600 ns -> high, wait 10 ms
//    02H = 0x40  (DSEL[3:0]="0100")
//    01H = 0x00  (SC=0, measurement mode)
//    00H = 0x70  (MSTBN=0 VTSEL=1 OSR=1 STME=1 ... MUTEN=0)
//    wait 100 us
//    00H = 0x71  (MUTEN=1)
//  Wire: CSN low for 16 bits (addr MSB first, then data), data set while CCLK
//  is low and latched by the DAC on the rising edge. CCLK = clk/(2*HP).
// ============================================================================
`default_nettype none

module spi_init #(
    parameter integer HP = 14                // CCLK half-period in clk25 cycles (14 -> 4.03 MHz)
) (
    input  wire clk,
    input  wire rst,
    output reg  pd_n,
    output reg  cs_n,
    output reg  sclk,
    output reg  mosi,
    output reg  done
);
    function [15:0] cmdv;
        input [2:0] i;
        begin
            case (i)
                3'd0: cmdv = 16'h0240;       // 02H = 0x40
                3'd1: cmdv = 16'h0100;       // 01H = 0x00
                3'd2: cmdv = 16'h0060;       // 00H config, MONO (STME=0)
                3'd3: cmdv = 16'h0061;       // 00H MUTEN=1, MONO
                default: cmdv = 16'h0000;
            endcase
        end
    endfunction

    localparam integer PDN_LO  = 25;          // 1 us
    localparam integer PDN_HI  = 250000;      // 10 ms @25 MHz
    localparam integer GAP     = 2*16*HP;     // gap between frames = one 2-byte frame time
    localparam integer GAP_MUTE = 11290;      // 100 us mute pause before the MUTEN write

    reg [2:0]  ci;
    reg [4:0]  bitc;
    reg [3:0]  ph;
    reg [31:0] cnt;
    reg [1:0]  st;
    reg [15:0] sh;
    wire [15:0] fcmd  = cmdv(3'd0);
    wire [15:0] nxcmd = cmdv(ci + 3'd1);

    always @(posedge clk) begin
        if (rst) begin
            st <= 2'd0; ci <= 3'd0; bitc <= 5'd0; ph <= 4'd0; cnt <= 32'd0;
            pd_n <= 1'b0; cs_n <= 1'b1; sclk <= 1'b0; mosi <= 1'b0; done <= 1'b0;
            sh <= 16'd0;
        end else begin
            case (st)
            2'd0: begin                                  // PDN low pulse
                pd_n <= 1'b0; cs_n <= 1'b1; sclk <= 1'b0;
                if (cnt == PDN_LO - 1) begin cnt <= 32'd0; pd_n <= 1'b1; st <= 2'd1; end
                else cnt <= cnt + 32'd1;
            end
            2'd1: begin                                  // PDN high, wait 10 ms
                if (cnt == PDN_HI - 1) begin
                    cnt <= 32'd0; ci <= 3'd0; bitc <= 5'd0; ph <= 4'd0;
                    sh <= fcmd; cs_n <= 1'b0; mosi <= fcmd[15];
                    st <= 2'd2;
                end else cnt <= cnt + 32'd1;
            end
            2'd2: begin                                  // 16 bits, CSN low
                cs_n <= 1'b0;
                if (ph < HP - 1) begin
                    ph <= ph + 4'd1;
                    sclk <= 1'b0;
                end else if (ph == HP - 1) begin
                    ph <= ph + 4'd1;
                    sclk <= 1'b1;                        // DAC latches MSB.. on this edge
                end else if (ph < 2 * HP - 1) begin
                    ph <= ph + 4'd1;
                    sclk <= 1'b1;
                end else begin
                    ph <= 4'd0;
                    sclk <= 1'b0;
                    sh   <= {sh[14:0], 1'b0};
                    mosi <= sh[14];
                    if (bitc == 5'd15) begin
                        bitc <= 5'd0;
                        cs_n <= 1'b1;
                        cnt  <= 32'd0;
                        st   <= 2'd3;
                    end else begin
                        bitc <= bitc + 5'd1;
                    end
                end
            end
            2'd3: begin                                  // inter-command gap
                cs_n <= 1'b1; sclk <= 1'b0;
                if (cnt == (((ci == 3'd2) ? GAP_MUTE : GAP) - 1)) begin
                    cnt <= 32'd0;
                    if (ci == 3'd3) begin
                        st <= 2'd4; done <= 1'b1;
                    end else begin
                        ci <= ci + 3'd1;
                        bitc <= 5'd0; ph <= 4'd0;
                        sh   <= nxcmd;
                        cs_n <= 1'b0; mosi <= nxcmd[15];
                        st <= 2'd2;
                    end
                end else cnt <= cnt + 32'd1;
            end
            default: begin                               // done: idle high
                cs_n <= 1'b1; sclk <= 1'b0; pd_n <= 1'b1; done <= 1'b1;
            end
            endcase
        end
    end

endmodule

`default_nettype wire
