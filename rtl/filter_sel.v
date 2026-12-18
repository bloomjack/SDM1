// ============================================================================
//  filter_sel — PT65-501L254 (BCD 8421 rotary switch) -> interpolator filter mode
//
//  Wiring: switch common to GND, sw_bcd[0..3] = weights 1,2,4,8 with pull-ups
//  (IO_PORT PULL_MODE=UP). The contacts are mechanical: 2-FF synchroniser, then the
//  code must stay unchanged for DEB clocks (~10 ms @ 112.896 MHz) before it is accepted.
//  Only codes 0..9 are valid; 10..15 and transient (break-before-make) codes are ignored
//  and the previous mode is held.  mode_chg is a 1-clk pulse on a new valid mode; the
//  filter switch sequence (fade out -> MUTEN=0 -> reload -> fade in) is driven by it.
// ============================================================================
`default_nettype none

module filter_sel #(
    parameter [20:0] DEB = 21'd1130000   // 10 ms @ 112.896 MHz
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [3:0] sw_bcd,
    output reg  [3:0] mode,
    output reg        mode_chg
);
    reg [3:0]  s0, s1, last;
    reg [20:0] cnt;

    always @(posedge clk) begin
        if (rst) begin
            s0 <= 4'd0; s1 <= 4'd0; last <= 4'd0; cnt <= 21'd0;
            mode <= 4'd0; mode_chg <= 1'b0;
        end else begin
            s0 <= sw_bcd;
            s1 <= s0;
            mode_chg <= 1'b0;
            if (s1 != last) begin
                last <= s1;
                cnt  <= 21'd0;
            end else if (cnt != DEB) begin
                cnt <= cnt + 21'd1;
            end else if ((last != mode) && (last <= 4'd9)) begin
                mode     <= last;
                mode_chg <= 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
