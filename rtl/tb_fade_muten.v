// ============================================================================
//  tb_fade_muten ??? standalone check of the rev H fade / MUTEN sequencer
//
//  Checks, in order:
//   1. reset: gain = 0, MUTEN = 0
//   2. fade-in is raised-cosine: at 10 % of the ramp the gain must be < 5 % of
//      nominal (a linear ramp would already be at 10 %)
//   3. fade-in duration  ~ IN_TICKS   (441)
//   4. fade-out duration ~ OUT_TICKS  (88) and MUTEN stays high throughout
//   5. MUTEN drops only after FLUSH_TICKS of zero data (128)
//   6. a stream that returns during FLUSH goes back to FADEIN without MUTEN
//      toggling at all
// ============================================================================
`timescale 1ns/1ps

module tb_fade_muten;
    localparam integer GN    = 105513;   // 0.805 Q1.17 (fade_lut.v)
    localparam integer IN_T  = 441;
    localparam integer OUT_T = 88;
    localparam integer FLUSH = 128;

    reg clk = 0;
    always #4.429 clk = ~clk;

    reg  rst = 1;
    reg  stream_ok = 0;
    reg  spi_done  = 0;
    reg  kill      = 0;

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

    fade_muten dut (
        .clk(clk), .rst(rst), .tick(tick),
        .stream_ok(stream_ok), .spi_done(spi_done),
        .gain(gain), .unmute(muten), .state(state), .kill(kill)
    );

    localparam [2:0] M_MUTED = 3'd0, M_UNMUTE = 3'd1, M_FADEIN = 3'd2,
                     M_IDLE = 3'd3, M_FADEOUT = 3'd4, M_FLUSH = 3'd5;

    integer errors = 0;
    integer t0, dur, n;
    integer muten_falls = 0;
    reg     armed = 0;
    reg     muten_d = 0;

    always @(posedge clk) begin
        muten_d <= muten;
        if (armed && muten_d && !muten) muten_falls <= muten_falls + 1;
    end

    task fail(input [255:0] m);
        begin
            errors = errors + 1;
            $display("FAIL: %0s", m);
        end
    endtask

    task wait_state(input [2:0] s, input integer limit);
        integer c;
        begin
            c = 0;
            while ((state !== s) && (c < limit)) begin
                @(posedge clk);
                c = c + 1;
            end
            if (state !== s) fail("state timeout");
        end
    endtask

    task wait_gain(input [17:0] g, input integer limit);
        integer c;
        begin
            c = 0;
            while ((gain !== g) && (c < limit)) begin
                @(posedge clk);
                c = c + 1;
            end
            if (gain !== g) fail("gain target timeout");
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;

        if (gain !== 18'd0)  fail("reset: gain not 0");
        if (muten !== 1'b0)  fail("reset: MUTEN not low");

        // ---- 1. unmute + fade-in ----
        @(negedge clk); spi_done = 1; stream_ok = 1;
        wait_state(M_FADEIN, 200);
        t0  = ticks;
        n   = 0;
        while ((ticks < t0 + 44) && (n < 400)) begin
            @(posedge clk);
            n = n + 1;
        end
        // raised cosine at u ~ 0.10 is 2.45 % of nominal; a linear ramp would be ~10 %
        if (gain > (GN / 20)) begin
            $display("FAIL: fade-in not cosine-shaped: gain=%0d at 10%% of ramp (need < %0d)",
                     gain, GN / 20);
            errors = errors + 1;
        end
        wait_gain(GN[17:0], 4000);
        wait_state(M_IDLE, 50);          // FSM criterion: phase reached 65535
        dur = ticks - t0;
        if (dur < IN_T - 3 || dur > IN_T + 3) begin
            $display("FAIL: fade-in %0d ticks, expected %0d", dur, IN_T);
            errors = errors + 1;
        end
        wait_state(M_IDLE, 50);

        // ---- 2. loss: fade-out duration, MUTEN must stay high ----
        @(negedge clk); stream_ok = 0;
        wait_state(M_FADEOUT, 100);
        t0 = ticks;
        wait_gain(18'd0, 2000);
        dur = ticks - t0;
        if (dur < OUT_T - 2 || dur > OUT_T + 2) begin
            $display("FAIL: fade-out %0d ticks, expected %0d", dur, OUT_T);
            errors = errors + 1;
        end
        if (muten !== 1'b1) fail("MUTEN dropped during fade-out");

        // ---- 3. flush, then MUTEN low ----
        wait_state(M_FLUSH, 50);
        t0 = ticks;
        while ((muten !== 1'b0) && ((ticks - t0) < 400)) @(posedge clk);
        dur = ticks - t0;
        if (muten !== 1'b0) fail("MUTEN never dropped after flush");
        if (dur < FLUSH - 3 || dur > FLUSH + 3) begin
            $display("FAIL: flush %0d ticks, expected %0d", dur, FLUSH);
            errors = errors + 1;
        end
        if (gain !== 18'd0) fail("MUTEN dropped with gain != 0");

        // ---- 4. re-acquire after a full mute ----
        @(negedge clk); stream_ok = 1;
        wait_state(M_FADEIN, 300);
        wait_gain(GN[17:0], 4000);
        if (muten !== 1'b1) fail("MUTEN did not return on re-acquire");

        // ---- 5. return DURING flush: no MUTEN toggle at all ----
        @(negedge clk); stream_ok = 0;
        wait_state(M_FLUSH, 2000);
        armed = 1;                      // watch for any MUTEN falling edge
        @(negedge clk); stream_ok = 1;
        wait_state(M_FADEIN, 300);
        wait_gain(GN[17:0], 4000);
        if (muten_falls != 0) begin
            $display("FAIL: MUTEN toggled %0d time(s) on a return during FLUSH", muten_falls);
            errors = errors + 1;
        end
        if (muten !== 1'b1) fail("MUTEN low after return during FLUSH");

        // ---- 6. kill: mute immediately, then restart through M_MUTED ----
        armed = 0;
        @(negedge clk); kill = 1;
        @(negedge clk);
        if (gain !== 18'd0) fail("kill did not force gain to 0");
        if (muten !== 1'b0) fail("kill did not force MUTEN low");
        if (state !== M_MUTED) fail("kill did not return the FSM to M_MUTED");
        kill = 0;
        wait_state(M_FADEIN, 400);
        wait_gain(GN[17:0], 4000);
        if (muten !== 1'b1) fail("MUTEN did not return after kill was released");

        // ---- summary ----
        if (errors == 0) begin
            $display("RESULT: PASS (cosine shape, out=%0d ticks, in=%0d ticks, flush=%0d)",
                     OUT_T, IN_T, FLUSH);
        end else begin
            $display("RESULT: FAIL (%0d errors)", errors);
        end
        $finish;
    end

    initial begin
        #2000000;
        $display("RESULT: FAIL (timeout, state=%0d)", state);
        $finish;
    end
endmodule
