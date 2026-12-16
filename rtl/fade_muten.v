// ============================================================================
//  fade_muten — output fade + AK4499EX MUTEN sequencer (rev H)
//
//  Both ramps are raised-cosine (fade_lut, 128 entries) instead of linear: the
//  envelope's first spectral sidelobe drops from ~-27 dB to ~-45 dB at the same
//  duration, which is what makes a loss/re-acquire click-free.
//
//  Asymmetric durations, because the two directions have different budgets:
//    OUT_TICKS = 88  (2.0 ms) - the fade must finish before the ~2.5 ms of valid
//                              audio still inside the pipeline runs out; longer
//                              would mean holding a frozen sample for too long.
//    IN_TICKS  = 441 (10 ms)  - nothing bounds the attack except time-to-sound;
//                              2 ms on loud material is itself a click.
//
//  MUTEN policy (rev G, kept): the pin is only released after gain has reached 0
//  AND FLUSH_TICKS have passed, so the zeros are already on the DAC pins. The pin
//  stays high while the fade runs, and a stream that returns during FLUSH goes
//  straight back to FADEIN without toggling MUTEN.
//
//  The caller (dac_top) must HOLD the last valid sample pair while stream_ok is
//  low. Otherwise the ramp would multiply zeros and this block would only act as
//  a timer; the audio would stop with a step at the interpolator input.
//
//  Timings are in fs ticks (one per output sample), not clocks, so they are
//  independent of the ratio of clk25 to fs_out.
// ============================================================================
`default_nettype none

module fade_muten #(
    parameter [17:0] GAIN_NOM       = 18'd105513,  // 0.805 in Q1.17 (AK4499EX 0 dBr, Note 8)
    parameter integer OUT_TICKS     = 88,          // 2.0 ms at 44.1 kHz
    parameter integer IN_TICKS      = 441,         // 10 ms
    parameter integer FLUSH_TICKS   = 128,         // 2.9 ms: zeros reach the pins
    parameter integer MUTE_MIN_TICKS = 8           // 181 us (DS p.35 needs >= 100 us)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        tick,          // 1 clk pulse per output sample
    input  wire        stream_ok,     // input path healthy (asrc_feeder)
    input  wire        spi_done,      // AK4499EX init finished
    input  wire        kill,          // critical fault (fault_agg): mute NOW, no fade
    output reg  [17:0] gain,          // Q1.17, registered
    output wire        unmute,        // 1 = DAC output enabled (MUTEN pin high)
    output wire [2:0]  state          // debug: FSM state
);
    reg muten;                        // 1 = unmute (drives the MUTEN pin)
    assign unmute = muten;
    // ceil(65536 / N) so the phase can always reach 65535
    localparam integer STEP_OUT = (65536 + OUT_TICKS - 1) / OUT_TICKS;
    localparam integer STEP_IN  = (65536 + IN_TICKS  - 1) / IN_TICKS;

    localparam [2:0] M_MUTED = 3'd0, M_UNMUTE = 3'd1, M_FADEIN = 3'd2,
                     M_IDLE  = 3'd3, M_FADEOUT = 3'd4, M_FLUSH = 3'd5;

    reg  [15:0] gph;                  // 0 = silent, 65535 = nominal
    reg  [2:0]  mst;
    reg  [15:0] hold_cnt;
    reg         up_req, dn_req;

    wire [6:0]  gidx  = gph[15:9];
    wire [17:0] lut_g;

    fade_lut lut (.i(gidx), .g(lut_g));

    wire gain_zero = (gph == 16'd0);
    wire gain_nom  = (gph == 16'd65535);

    // gain is registered: the LUT mux tree stays out of dt_chain's multiplier path
    always @(posedge clk) begin
        if (rst)       gain <= 18'd0;
        else if (kill) gain <= 18'd0;        // immediate: the data is already invalid
        else           gain <= lut_g;
    end

    always @(posedge clk) begin
        if (rst || kill) begin
            mst      <= M_MUTED;
            hold_cnt <= 16'd0;
            muten    <= 1'b0;
            up_req   <= 1'b0;
            dn_req   <= 1'b0;
        end else begin
            up_req <= 1'b0;
            dn_req <= 1'b0;
            case (mst)
            M_MUTED: begin
                muten <= 1'b0;
                if (spi_done && stream_ok && hold_cnt >= MUTE_MIN_TICKS[15:0]) begin
                    hold_cnt <= 16'd0;
                    mst      <= M_UNMUTE;
                end else if (tick && hold_cnt != 16'hFFFF) begin
                    hold_cnt <= hold_cnt + 16'd1;
                end
            end
            M_UNMUTE: begin
                muten <= 1'b1;
                if (tick) begin
                    if (hold_cnt >= 16'd8) begin
                        hold_cnt <= 16'd0;
                        mst      <= M_FADEIN;
                    end else begin
                        hold_cnt <= hold_cnt + 16'd1;
                    end
                end
            end
            M_FADEIN: begin
                muten  <= 1'b1;
                up_req <= 1'b1;
                if (!stream_ok)   mst <= M_FADEOUT;
                else if (gain_nom) mst <= M_IDLE;
            end
            M_IDLE: begin
                muten <= 1'b1;
                if (!stream_ok) mst <= M_FADEOUT;
            end
            M_FADEOUT: begin
                muten  <= 1'b1;                 // stay open while the fade runs
                dn_req <= 1'b1;
                if (stream_ok) begin
                    mst <= M_FADEIN;            // came back mid-fade: ramp up again
                end else if (gain_zero) begin
                    hold_cnt <= 16'd0;
                    mst      <= M_FLUSH;
                end
            end
            M_FLUSH: begin                      // gain = 0, MUTEN still high, pipeline drains
                muten <= 1'b1;
                if (stream_ok) begin
                    mst <= M_FADEIN;            // data is already zero: no MUTEN toggle
                end else if (tick) begin
                    if (hold_cnt >= FLUSH_TICKS[15:0]) begin
                        muten    <= 1'b0;
                        hold_cnt <= 16'd0;
                        mst      <= M_MUTED;
                    end else begin
                        hold_cnt <= hold_cnt + 16'd1;
                    end
                end
            end
            default: mst <= M_MUTED;
            endcase
        end
    end

    // ramp integrator: exactly one step per output tick
    always @(posedge clk) begin
        if (rst || kill) begin
            gph <= 16'd0;
        end else if (tick) begin
            if (up_req) begin
                gph <= (gph > 16'd65535 - STEP_IN[15:0]) ? 16'd65535 : gph + STEP_IN[15:0];
            end else if (dn_req) begin
                gph <= (gph < STEP_OUT[15:0]) ? 16'd0 : gph - STEP_OUT[15:0];
            end
        end
    end

    assign state = mst;

endmodule

`default_nettype wire
