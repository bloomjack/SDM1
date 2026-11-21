// ============================================================================
//  tb_servo_div — equivalence of the asrc_servo divider before/after rev H7c.
//  OLD: one bit per clock (41-bit compare + 41-bit subtract in the same cycle).
//  NEW: one bit per two clocks (subtract in cycle 1, apply in cycle 2) - the build's
//  worst path (servo/dcnt -> servo/rem 8.64 ns) was exactly compare+subtract.
//  Same restoring MSB-first algorithm and same operand widths as asrc_servo.v
//  (DW = 46+ACQ_LOG2 = 56 dividend, 40-bit divisor); the quotient must be identical.
// ============================================================================
`timescale 1ns/1ps
module tb_servo_div;
    localparam integer DW = 56;
    reg clk = 0, rst = 1, go = 0;
    reg [DW-1:0] dvd = 0;
    reg [39:0]   dvs = 1;

    // ---------------- OLD (rev H7b) ----------------
    reg [40:0] rem_o; reg [35:0] q_o; reg [6:0] dcnt_o; reg busy_o;
    always @(posedge clk) begin
        if (rst) begin rem_o <= 0; q_o <= 0; dcnt_o <= 0; busy_o <= 0; end
        else if (go) begin rem_o <= 0; q_o <= 0; dcnt_o <= DW; busy_o <= 1; end
        else if (busy_o) begin
            if (dcnt_o == 0) busy_o <= 0;
            else begin
                if ({rem_o[39:0], dvd[dcnt_o-1]} >= {1'b0, dvs}) begin
                    rem_o <= {rem_o[39:0], dvd[dcnt_o-1]} - {1'b0, dvs};
                    q_o   <= {q_o[34:0], 1'b1};
                end else begin
                    rem_o <= {rem_o[39:0], dvd[dcnt_o-1]};
                    q_o   <= {q_o[34:0], 1'b0};
                end
                dcnt_o <= dcnt_o - 1;
            end
        end
    end

    // ---------------- NEW (rev H7c) ----------------
    reg [40:0] rem_n; reg [35:0] q_n; reg [6:0] dcnt_n; reg busy_n, dsub, ge;
    reg [41:0] sub;
    wire [5:0]  dib   = (dcnt_n == 7'd0) ? 6'd0 : (dcnt_n[5:0] - 6'd1);
    wire [41:0] sub_w = {1'b0, rem_n[39:0], dvd[dib]} - {2'b00, dvs};
    always @(posedge clk) begin
        if (rst) begin rem_n <= 0; q_n <= 0; dcnt_n <= 0; busy_n <= 0; dsub <= 0; sub <= 0; ge <= 0; end
        else if (go) begin rem_n <= 0; q_n <= 0; dcnt_n <= DW; busy_n <= 1; dsub <= 0; end
        else if (busy_n) begin
            if (!dsub) begin
                if (dcnt_n == 0) busy_n <= 0;
                else begin sub <= sub_w; ge <= ~sub_w[41]; dsub <= 1; end
            end else begin
                rem_n  <= ge ? sub[40:0] : {rem_n[39:0], dvd[dib]};
                q_n    <= {q_n[34:0], ge};
                dcnt_n <= dcnt_n - 1;
                dsub   <= 0;
            end
        end
    end

    integer errs = 0, checked = 0;

    task run(input [DW-1:0] a, input [39:0] b);
        begin
            @(negedge clk); dvd = a; dvs = b; go = 1;
            @(negedge clk); go = 0;
            @(posedge clk);                       // both start here
            while (busy_o | busy_n) @(posedge clk);
            #1;
            checked = checked + 1;
            if (q_o !== q_n) begin
                errs = errs + 1;
                $display("MISMATCH dvd=%0d dvs=%0d q_old=%0d q_new=%0d", a, b, q_o, q_n);
            end
        end
    endtask

    integer j;
    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk) rst = 0;

        // acquisition periods the servo really sees (44.1k..192k, 1024 frames)
        run((56'd1 << 54) + 56'd1310720, 40'd2621440);      // 44.1k
        run((56'd1 << 54) + 56'd1310720, 40'd2621440 - 40'd1);
        run((56'd1 << 54) + 56'd1204224, 40'd2408448);      // 48k
        run((56'd1 << 54) + 56'd602112,  40'd1204224);      // 96k
        run((56'd1 << 54) + 56'd301056,  40'd602112);       // 192k
        run((56'd1 << 54) + 56'd300000,  40'd600000);
        run(56'd1, 40'd1);                                 // smallest
        run(56'h3_FFFF_FFFF_FFFF, 40'hFF_FFFF_FFFF);        // largest
        for (j = 0; j < 60; j = j + 1) begin
            run({$random, $random} & 56'h0FFF_FFFF_FFFF_FFFF,
                (($random & 40'h3FFF_FFFF) + 40'd2));
        end
        if (errs == 0) $display("RESULT: PASS  (%0d operands, quotient bit-identical)", checked);
        else           $display("RESULT: FAIL  (%0d mismatches of %0d)", errs, checked);
        $finish;
    end

    always #4 clk = ~clk;
endmodule
