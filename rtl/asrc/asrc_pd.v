// ============================================================================
//  asrc_pd — timestamp phase detector (RESP_asrc_roadmap §4.2)        rev B
//
//  A free-running 40-bit clk counter is captured at every input frame pulse.
//    ts      : timestamp of the frame (clk cycles, wraps after 2^40 = 2.7 h @112.9 MHz;
//              the servo works on differences, modulo 2^40)
//    period  : exact ts[n] - ts[n-1]  (no lost cycle between frames)
//    err     : period - nom  (kept for the rev A interface)
//    timeout : no frame for > TMAX cycles -> feed into stream_ok (and stop the servo)
//
//  The servo should compare ts with ITS OWN accumulated prediction (phase error,
//  fractional bits in the NCO), not integrate err against an integer nom: nom can not
//  hold the fractional period (e.g. 2559.94 clk for 44.1 kHz +23 ppm).
//
//  rev B (verifier, 2026-11-19), vs rev A:
//   * rev A reset cnt to 0 on the frame cycle and counted only the cycles between, so
//     cnt = period - 1: err = -1 at exact lock = 1/2560 = 391 ppm bias, integrated
//     forever by a type-2 loop (tb_pd: 19 reports, sum(err) = -19);
//   * rev A cnt wrapped silently after 2^24 cycles (149 ms) on stream loss
//     ("saturates naturally" was not true) -> now timeout + saturation;
//   * timestamps exported for a true phase detector.
// ============================================================================
`default_nettype none

module asrc_pd #(
    parameter integer TMAX = 20000          // > 1/32 kHz = 3528 clk; 177 us at 112.9 MHz
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               frame,        // 1 clk pulse per input frame (synchronised)
    input  wire signed [23:0] nom,          // expected period, clk cycles (rev A interface)
    output reg         [39:0] ts,
    output reg         [23:0] period,
    output reg  signed [23:0] err,
    output reg                done,
    output reg                timeout
);
    reg [39:0] tcnt;
    reg [23:0] since;
    reg        seen;

    always @(posedge clk) begin
        if (rst) begin
            tcnt <= 40'd0; since <= 24'd0; seen <= 1'b0;
            ts <= 40'd0; period <= 24'd0; err <= 24'sd0; done <= 1'b0; timeout <= 1'b1;
        end else begin
            tcnt <= tcnt + 40'd1;
            done <= 1'b0;
            if (frame) begin
                ts    <= tcnt;
                since <= 24'd0;
                if (seen && !timeout) begin
                    period <= tcnt[23:0] - ts[23:0];            // exact, modulo 2^24
                    err    <= $signed(tcnt[23:0] - ts[23:0]) - nom;
                    done   <= 1'b1;
                end
                seen    <= 1'b1;
                timeout <= 1'b0;
            end else begin
                if (since != 24'hFFFFFF) since <= since + 24'd1;
                if (since >= TMAX[23:0])  timeout <= 1'b1;
            end
        end
    end

endmodule

`default_nettype wire
