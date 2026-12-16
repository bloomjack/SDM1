// ============================================================================
//  tb_mute_timing - deterministic MUTE/fade timing measurements (ticks at fs).
//  Covers: initial unmute, fade-out+flush, re-acquire, short dropout (< fade-out),
//  return during FLUSH, kill (immediate mute) + recovery, and stream_ok chatter.
//  1 tick = one output sample (22.68 us at 44.1 kHz); the TB tick is every 4 clocks
//  so the tick counts match hardware, the wall-clock is just shorter.
// ============================================================================
`timescale 1ns/1ps

module tb_mute_timing;
    localparam [17:0] GN      = 18'd105513;
    localparam integer OUT_T  = 88, IN_T = 441, FLUSH = 128, MUTE_MIN = 8;

    localparam [2:0] M_MUTED = 3'd0, M_UNMUTE = 3'd1, M_FADEIN = 3'd2,
                     M_IDLE  = 3'd3, M_FADEOUT = 3'd4, M_FLUSH = 3'd5;

    reg clk = 0;
    always #4.429 clk = ~clk;

    reg  rst = 1, stream_ok = 0, spi_done = 0, kill = 0;
    wire [17:0] gain;
    wire        muten;
    wire [2:0]  state;

    reg  [2:0] tk = 3'd0;
    wire       tick = (tk == 3'd3);
    integer    ticks = 0;
    always @(posedge clk) begin
        tk <= (tk == 3'd3) ? 3'd0 : tk + 3'd1;
        if (tk == 3'd3) ticks <= ticks + 1;
    end

    fade_muten #(.GAIN_NOM(GN), .OUT_TICKS(OUT_T), .IN_TICKS(IN_T),
                 .FLUSH_TICKS(FLUSH), .MUTE_MIN_TICKS(MUTE_MIN)) dut (
        .clk(clk), .rst(rst), .tick(tick), .stream_ok(stream_ok),
        .spi_done(spi_done), .kill(kill), .gain(gain), .unmute(muten), .state(state)
    );

    integer errors = 0;
    integer t0, dur, n, muten_falls = 0;
    reg muten_q = 0;
    always @(posedge clk) begin
        muten_q <= muten;
        if (muten_q && !muten) muten_falls <= muten_falls + 1;
    end

    task fail(input [255:0] m);
        begin errors = errors + 1; $display("FAIL: %0s", m); end
    endtask

    task wait_ticks(input integer k);
        integer c; begin c = ticks + k; while (ticks < c) @(posedge clk); end
    endtask

    task wait_state(input [2:0] s, input integer lim);
        integer c; begin
            c = 0;
            while ((state !== s) && (c < lim)) begin @(posedge clk); c = c + 1; end
            if (state !== s) fail("state timeout");
        end
    endtask

    task wait_gain(input [17:0] g, input integer lim);
        integer c; begin
            c = 0;
            while ((gain !== g) && (c < lim)) begin @(posedge clk); c = c + 1; end
            if (gain !== g) fail("gain target timeout");
        end
    endtask

    task wait_muten(input v, input integer lim);
        integer c; begin
            c = 0;
            while ((muten !== v) && (c < lim)) begin @(posedge clk); c = c + 1; end
            if (muten !== v) fail("muten timeout");
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;
        wait_ticks(2);

        // ---- 1. initial unmute: stream_ok + spi_done -> MUTEN high -> gain nominal ----
        @(negedge clk); spi_done = 1; stream_ok = 1;
        t0 = ticks;
        wait_muten(1'b1, 100);
        dur = ticks - t0;
        $display("T1 mute residual->MUTEN: %0d ticks (%.2f ms), MUTE_MIN=%0d",
                 dur, dur / 44.1, MUTE_MIN);
        t0 = ticks;
        wait_gain(GN, 6000);
        dur = ticks - t0;
        $display("T1 MUTEN high->gain=NOM: %0d ticks (%.2f ms), expected ~%0d",
                 dur, dur / 44.1, 8 + IN_T);
        if (dur < 8 + IN_T - 4 || dur > 8 + IN_T + 4) fail("fade-in timing");

        // ---- 2. loss: fade-out 88, then flush 128 -> MUTEN low ----
        @(negedge clk); stream_ok = 0;
        t0 = ticks;
        wait_gain(18'd0, 4000);
        dur = ticks - t0;
        $display("T2 loss->gain=0        : %0d ticks (%.2f ms), expected ~%0d", dur, dur / 44.1, OUT_T);
        if (dur < OUT_T - 3 || dur > OUT_T + 3) fail("fade-out timing");
        if (muten !== 1'b1) fail("MUTEN dropped during fade-out");
        wait_muten(1'b0, 4000);
        dur = ticks - t0;
        $display("T2 loss->MUTEN low     : %0d ticks (%.2f ms), expected ~%0d",
                 dur, dur / 44.1, OUT_T + FLUSH);
        if (dur < OUT_T + FLUSH - 4 || dur > OUT_T + FLUSH + 4) fail("loss->MUTEN timing");
        if (gain !== 18'd0) fail("MUTEN low with gain != 0");

        // ---- 3. re-acquire after a full mute ----
        @(negedge clk); stream_ok = 1;
        t0 = ticks;
        wait_gain(GN, 6000);
        dur = ticks - t0;
        $display("T3 restore->gain=NOM   : %0d ticks (%.2f ms), expected ~%0d",
                 dur, dur / 44.1, MUTE_MIN + 8 + IN_T);
        if (dur < MUTE_MIN + 8 + IN_T - 5 || dur > MUTE_MIN + 8 + IN_T + 5) fail("restore timing");

        // ---- 4. short dropout (< fade-out): no MUTEN toggle, no full mute ----
        muten_falls = 0;
        @(negedge clk); stream_ok = 0;
        wait_ticks(20);
        @(negedge clk); stream_ok = 1;
        wait_state(M_IDLE, 6000);
        if (muten_falls != 0) fail("MUTEN toggled on a short dropout");
        $display("T4 short dropout (20 t): recovered, MUTEN toggles=%0d", muten_falls);

        // ---- 5. return during FLUSH: FADEIN without MUTEN toggle ----
        @(negedge clk); stream_ok = 0;
        wait_state(M_FLUSH, 4000);
        muten_falls = 0;
        @(negedge clk); stream_ok = 1;
        wait_state(M_FADEIN, 100);
        wait_gain(GN, 6000);
        if (muten_falls != 0) fail("MUTEN toggled on a return during FLUSH");
        $display("T5 return in FLUSH     : recovered, MUTEN toggles=%0d", muten_falls);

        // ---- 6. kill: immediate mute, recovery after kill drops ----
        @(negedge clk); kill = 1;
        @(negedge clk); kill = 0;
        @(negedge clk);
        if (gain !== 18'd0)  fail("kill did not force gain 0");
        if (muten !== 1'b0)  fail("kill did not force MUTEN low");
        if (state !== M_MUTED) fail("kill did not go to M_MUTED");
        t0 = ticks;
        wait_gain(GN, 6000);
        dur = ticks - t0;
        $display("T6 kill->gain=NOM      : %0d ticks (%.2f ms), expected ~%0d",
                 dur, dur / 44.1, MUTE_MIN + 8 + IN_T);
        if (dur < MUTE_MIN + 8 + IN_T - 5 || dur > MUTE_MIN + 8 + IN_T + 5) fail("kill recovery timing");

        // ---- 7. chatter: 20 short stream_ok toggles, then recover ----
        for (n = 0; n < 20; n = n + 1) begin
            @(negedge clk); stream_ok = 0;
            wait_ticks(3);
            @(negedge clk); stream_ok = 1;
            wait_ticks(3);
        end
        wait_state(M_IDLE, 6000);
        wait_gain(GN, 6000);
        $display("T7 chatter (20x3t)     : recovered to IDLE");

        if (errors == 0)
            $display("RESULT: PASS (T1..T7)");
        else
            $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end

    initial begin
        #20000000;
        $display("RESULT: FAIL (timeout, state=%0d)", state);
        $finish;
    end
endmodule
