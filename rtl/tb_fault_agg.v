// ============================================================================
//  tb_fault_agg ??? policy check for the fault aggregator
//
//   1. reset: no fault
//   2. a WARN source (core_late) raises level=1 and NOT kill, but is recorded in src
//   3. a CRITICAL source (dt_ovf) raises kill within 2 clocks and level=2
//   4. kill is held KILL_HOLD ticks after the last critical event, then released
//   5. modulator clamp pulses fill the leaky bucket: SAT_LIMIT pulses -> critical
//   6. a new acquisition (run rising) clears the sticky src history
// ============================================================================
`timescale 1ns/1ps

module tb_fault_agg;
    reg clk = 0;
    always #4.429 clk = ~clk;

    reg rst = 1;
    reg tick = 0;
    reg run = 0;
    reg core_udf = 0, core_ovf = 0, core_late = 0, rx_ovf = 0, slot_err = 0;
    reg dt_ovf = 0, mbd_ovf = 0, sdm_sat = 0;

    wire       kill;
    wire [1:0] level;
    wire [7:0] src;

    localparam integer HOLD  = 20;
    localparam [7:0]   SLIM  = 8'd3;

    fault_agg #(.KILL_HOLD(HOLD), .SAT_LIMIT(SLIM), .SAT_DECAY(8)) dut (
        .clk(clk), .rst(rst), .tick(tick), .run(run),
        .core_udf(core_udf), .core_ovf(core_ovf), .core_late(core_late),
        .rx_ovf(rx_ovf), .slot_err(slot_err),
        .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat),
        .kill(kill), .level(level), .src(src)
    );

    reg [2:0] tk = 3'd0;
    integer ticks = 0;
    always @(posedge clk) begin
        tk <= (tk == 3'd3) ? 3'd0 : tk + 3'd1;
        tick <= (tk == 3'd3);
        if (tk == 3'd3) ticks <= ticks + 1;
    end

    integer errors = 0;
    integer t0, n;

    task fail(input [255:0] m);
        begin
            errors = errors + 1;
            $display("FAIL: %0s", m);
        end
    endtask

    task wait_ticks(input integer k);
        integer c;
        begin
            c = ticks + k;
            while (ticks < c) @(posedge clk);
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;
        wait_ticks(2);

        if (kill !== 1'b0 || level !== 2'd0 || src !== 8'd0) fail("reset state not clean");

        // ---- warn source: level 1, no kill, recorded ----
        @(negedge clk); core_late = 1;
        @(negedge clk); core_late = 0;
        wait_ticks(2);
        if (kill !== 1'b0)                fail("warn source raised kill");
        if (level !== 2'd1)               fail("warn source did not raise level=1");
        if (src[2] !== 1'b1)              fail("warn source not recorded in src[2]");

        // ---- WARN_HOLD duration (verifier V-14): must be ~4410 ticks, not 314 ----
        t0 = ticks;
        n  = 0;
        while ((level === 2'd1) && (n < 22000)) begin
            @(posedge clk);
            n = n + 1;
        end
        if ((ticks - t0) < 4400) begin
            $display("FAIL: warn level lasted %0d ticks, expected ~4410", ticks - t0);
            errors = errors + 1;
        end

        // ---- critical source as a 1-clock EVENT (verifier V-12): kill now ----
        @(negedge clk); mbd_ovf = 1;
        @(negedge clk); mbd_ovf = 0;
        @(negedge clk); dt_ovf = 1;
        @(negedge clk); dt_ovf = 0;
        wait_ticks(1);
        if (kill !== 1'b1)                fail("critical source did not raise kill");
        if (level !== 2'd2)               fail("critical source did not raise level=2");
        if (src[5] !== 1'b1)              fail("dt_ovf not recorded in src[5]");
        if (src[6] !== 1'b1)              fail("1-clk mbd_ovf not recorded in src[6]");

        // ---- kill is held, then released ----
        t0 = ticks;
        n  = 0;
        while ((kill === 1'b1) && (n < 400)) begin
            @(posedge clk);
            n = n + 1;
        end
        if (kill !== 1'b0) fail("kill never released");
        if ((ticks - t0) < HOLD - 2) begin
            $display("FAIL: kill released after %0d ticks, expected >= %0d", ticks - t0, HOLD - 2);
            errors = errors + 1;
        end
        wait_ticks(2);
        if (level === 2'd2) fail("level stayed critical after kill");

        // ---- leaky bucket: SLIM clamps -> critical ----
        for (n = 0; n < SLIM; n = n + 1) begin
            @(negedge clk); sdm_sat = 1;
            @(negedge clk); sdm_sat = 0;
            @(negedge clk);
        end
        wait_ticks(1);
        if (kill !== 1'b1) fail("SAT_LIMIT clamps did not raise kill");
        if (src[7] !== 1'b1) fail("sdm_sat not recorded in src[7]");

        // ---- new acquisition clears history ----
        @(negedge clk); run = 1;
        @(negedge clk); run = 0;
        wait_ticks(2);
        if (src !== 8'd0) begin
            $display("FAIL: src not cleared on run rising edge (src=%02x)", src);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("RESULT: PASS (warn/critical split, kill hold, leaky bucket, src clear)");
        else
            $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end

    initial begin
        #5000000;
        $display("RESULT: FAIL (timeout)");
        $finish;
    end
endmodule
