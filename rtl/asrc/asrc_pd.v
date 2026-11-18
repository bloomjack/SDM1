// ============================================================================
//  asrc_pd — timestamp phase detector (RESP_asrc_roadmap §4.2)
//
//  Counts clk cycles between rising edges of the (oversampled, synchronised)
//  input frame marker and reports the raw period. The servo compares it with the
//  nominal period of the detected input rate; FIFO fill is used only for the very
//  slow centring (<= 0.1 Hz), never as the phase detector.
//
//  frame : 1-cycle pulse in the clk domain, one per input LRCK period
//  cnt   : raw period in clk cycles (valid on `done`)
//  err   : cnt - nom, signed (nom is the servo's current estimate)
// ============================================================================
`default_nettype none

module asrc_pd (
    input  wire               clk,
    input  wire               rst,
    input  wire               frame,        // 1 clk pulse per input frame
    input  wire signed [23:0] nom,          // expected period, clk cycles
    output reg  signed [23:0] err,
    output reg                done
);
    reg [23:0] cnt;
    reg        seen;

    always @(posedge clk) begin
        if (rst) begin
            cnt  <= 24'd0;
            seen <= 1'b0;
            err  <= 24'sd0;
            done <= 1'b0;
        end else begin
            done <= 1'b0;
            if (frame) begin
                if (seen) begin
                    err  <= $signed({1'b0, cnt}) - nom;   // exact period error
                    done <= 1'b1;
                end
                seen <= 1'b1;
                cnt  <= 24'd0;
            end else if (seen) begin
                cnt <= cnt + 24'd1;                        // saturates naturally on 24 bit
            end
        end
    end

endmodule

`default_nettype wire
