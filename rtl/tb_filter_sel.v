// ============================================================================
//  tb_filter_sel — BCD switch: glitches ignored, 0..9 accepted, 10..15 ignored
// ============================================================================
`timescale 1ns/1ps
module tb_filter_sel;
    reg clk = 0;
    always #4.429 clk = ~clk;

    reg rst = 1;
    reg [3:0] sw = 0;
    wire [3:0] mode;
    wire mode_chg;
    integer nchg = 0;

    filter_sel #(.DEB(21'd8)) dut (
        .clk(clk), .rst(rst), .sw_bcd(sw), .mode(mode), .mode_chg(mode_chg));

    always @(posedge clk) if (mode_chg) nchg = nchg + 1;

    integer bad = 0;
    task wait_stable;
        integer i;
        begin
            for (i = 0; i < 30; i = i + 1) @(posedge clk);
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        rst = 0;
        repeat (5) @(posedge clk);

        // transient codes: must not be accepted
        sw = 4'd3; repeat (3) @(posedge clk);
        sw = 4'd5; repeat (3) @(posedge clk);
        sw = 4'd7; repeat (3) @(posedge clk);
        sw = 4'd9; repeat (3) @(posedge clk);
        sw = 4'd2; repeat (3) @(posedge clk);
        if (mode !== 4'd0) bad = bad + 1;

        // stable code 6 -> accepted once
        sw = 4'd6; wait_stable;
        if (mode !== 4'd6) bad = bad + 1;

        // invalid code 12 (1100) -> ignored, mode stays 6
        sw = 4'd12; wait_stable;
        if (mode !== 4'd6) bad = bad + 1;

        // stable code 9 -> accepted
        sw = 4'd9; wait_stable;
        if (mode !== 4'd9) bad = bad + 1;

        // stable code 0 -> back to default
        sw = 4'd0; wait_stable;
        if (mode !== 4'd0) bad = bad + 1;

        if (bad != 0) begin
            $display("FAIL: %0d checks failed, mode=%0d nchg=%0d", bad, mode, nchg);
            $display("RESULT: FAIL");
        end else begin
            $display("PASS: glitches ignored, 6/9/0 accepted, 12 ignored (nchg=%0d)", nchg);
            $display("RESULT: PASS");
        end
        $finish;
    end
endmodule
