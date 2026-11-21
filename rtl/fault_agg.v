// ============================================================================
//  fault_agg — one place that decides what a fault MEANS (rev H)
//
//  Until now each block flagged its own error and only the input side was aggregated
//  (asrc_feeder.ok_raw). Internal faults had no path to the mute at all: the MBD FIFO
//  could drop codes silently (k_ready was never connected), the interpolator FIFO
//  could refuse a write, and modulator overload was invisible. This block closes that
//  and splits faults into two policies:
//
//    CRITICAL -> kill: mute NOW, no fade. The damaged data is already downstream of the
//      detection point (ring overwrite, dropped MBD code, clamped modulator state), so
//      a 2 ms fade would play it out. A short click is the lesser evil; the DAC is
//      re-armed through the normal M_MUTED -> UNMUTE -> FADEIN path.
//      Sources: core_ovf (dense ring overwritten), dt_ovf (interp FIFO overflow),
//      mbd_ovf (serializer FIFO overflow), sdm_sat (leaky bucket over SAT_LIMIT).
//
//    WARN -> level only, audio keeps playing. Transient events that are legal during
//      re-acquisition: core_udf (window not legal -> that tick is 0), core_late (a tick
//      arrived while a window was still being computed), rx_ovf (one input word lost),
//      slot_err (short I2S slot), mon_err (pcm_mon job queue overflow - monitor path
//      only, must never mute the AK4499EX). Muting on these is what caused the old
//      "sticky flag" failure, so they are recorded, not acted upon. mon_err is warn only
//      and is NOT in src[]: all 8 src bits are taken, and the monitor is diagnostic.
//
//  src[] is sticky and cleared on a new acquisition (rising edge of servo run), i.e. it
//  answers "what went wrong since the last lock". kill itself is held KILL_HOLD ticks
//  after the last critical event so a burst cannot chatter the DAC.
// ============================================================================
`default_nettype none

module fault_agg #(
    parameter integer KILL_HOLD = 4410,   // 100 ms at 44.1 kHz
    parameter integer WARN_HOLD = 4410,   // 100 ms: level stays at 1 after a warn event
    parameter [7:0]   SAT_LIMIT = 8'd8,   // clamps accumulated in the leaky bucket
    parameter integer SAT_DECAY = 1024    // one bucket step drained per N ticks (~23 ms)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        tick,          // fs tick
    input  wire        run,           // servo run (rising edge = new acquisition)
    // input-side status (from asrc_feeder via dbg_status)
    input  wire        core_udf,
    input  wire        core_ovf,
    input  wire        core_late,
    input  wire        rx_ovf,
    input  wire        slot_err,
    // output-side / datapath status
    input  wire        dt_ovf,        // interp FIFO write refused
    input  wire        mbd_ovf,       // MBD serializer FIFO write refused
    input  wire        sdm_sat,       // 1-clk pulse per clamped modulator state
    input  wire        mon_err,       // pcm_mon job queue overflow (warn only)
    output reg         kill,          // 1 = mute now
    output reg  [1:0]  level,         // 0 ok, 1 warning, 2 critical
    output reg  [7:0]  src            // sticky: {sdm_sat,mbd_ovf,dt_ovf,slot_err,
                                      //          rx_ovf,core_late,core_ovf,core_udf}
);
    reg        run_q;
    reg [15:0] hold;
    reg [11:0] warn_hold;
    reg [7:0]  sat_cnt;
    reg [9:0]  decay;
    wire [7:0] flags = {sdm_sat, mbd_ovf, dt_ovf, slot_err,
                        rx_ovf, core_late, core_ovf, core_udf};
    wire       sat_over = (sat_cnt >= SAT_LIMIT);
    wire       warn     = core_udf | core_late | rx_ovf | slot_err | mon_err;

    always @(posedge clk) begin
        if (rst) begin
            run_q   <= 1'b0;
            hold    <= 16'd0;
            warn_hold <= 12'd0;
            sat_cnt <= 8'd0;
            decay   <= 10'd0;
            kill    <= 1'b0;
            level   <= 2'd0;
            src     <= 8'd0;
        end else begin
            run_q <= run;

            // leaky bucket: clamping events accumulate, drain slowly
            if (sdm_sat) begin
                sat_cnt <= (sat_cnt == 8'hFF) ? sat_cnt : sat_cnt + 8'd1;
            end else if (tick) begin
                if (decay == SAT_DECAY[9:0] - 10'd1) begin
                    decay   <= 10'd0;
                    sat_cnt <= (sat_cnt == 8'd0) ? 8'd0 : sat_cnt - 8'd1;
                end else begin
                    decay <= decay + 10'd1;
                end
            end

            // hold the mute for KILL_HOLD ticks after the last critical event
            if (core_ovf | dt_ovf | mbd_ovf | sat_over) hold <= KILL_HOLD[15:0];
            else if (tick && hold != 16'd0)             hold <= hold - 16'd1;

            kill  <= core_ovf | dt_ovf | mbd_ovf | sat_over | (hold != 16'd0);
            level <= (core_ovf | dt_ovf | mbd_ovf | sat_over | (hold != 16'd0)) ? 2'd2 :
                     (warn | (warn_hold != 12'd0)) ? 2'd1 : 2'd0;

            // a warning is visible for WARN_HOLD ticks, so a 1-clock event is not missed
            // by a slow monitor (the LA taps sample at 10..100 MHz, 1 clk = 8.9 ns)
            if (warn)                        warn_hold <= WARN_HOLD[11:0];
            else if (tick && warn_hold != 12'd0) warn_hold <= warn_hold - 12'd1;

            // history since the last acquisition
            if (run && !run_q) src <= 8'd0;
            else               src <= src | flags;
        end
    end

endmodule

`default_nettype wire
