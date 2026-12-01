// T31: asrc_core_t with TWO_WIN=1. The ring is filled directly (cascade idle), two
// windows are requested (n/mu and n2/mu2); the four results must equal a reference
// asrc_lag run on the same six samples per window and channel.
`timescale 1ns/1ps
`default_nettype none

module tb_core_two_win;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;
    reg rst = 1'b1;

    reg in_valid = 1'b0, in_ch = 1'b0, tick = 1'b0, win_go = 1'b0, en = 1'b1;
    reg signed [25:0] in_data = 26'sd0;
    reg [15:0] n_i = 16'd100, n2_i = 16'd108;
    reg [23:0] mu_i = 24'h800000, mu2_i = 24'h400000;
    wire in_ready;
    wire signed [25:0] out_l, out_r, out_l2, out_r2;
    wire out_valid, out_valid2, udf, ovf, late;
    wire signed [15:0] slack_l;
    wire [7:0] udf_n, ovf_n;
    wire dbg_dense;

    asrc_core_t #(.TWO_WIN(1)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
        .in_ready(in_ready), .tick(tick), .win_go(win_go), .n_i(n_i), .mu_i(mu_i),
        .n2_i(n2_i), .mu2_i(mu2_i), .err_clr(1'b0), .en(en),
        .out_l(out_l), .out_r(out_r), .out_valid(out_valid),
        .out_l2(out_l2), .out_r2(out_r2), .out_valid2(out_valid2),
        .udf(udf), .ovf(ovf), .late(late), .slack_l(slack_l),
        .udf_n(udf_n), .ovf_n(ovf_n), .dbg_dense(dbg_dense)
    );

    // reference Lagrange (trusted module, same arithmetic)
    reg  ref_start = 1'b0;
    reg  signed [25:0] rd0, rd1, rd2, rd3, rd4, rd5;
    reg  [23:0] rmu;
    wire signed [25:0] ry;
    wire rdone;
    asrc_lag ref (.clk(clk), .rst(rst), .start(ref_start),
        .d0(rd0), .d1(rd1), .d2(rd2), .d3(rd3), .d4(rd4), .d5(rd5),
        .mu(rmu), .y(ry), .done(rdone));

    integer i, j, bad, phase;
    reg signed [25:0] exp [0:3];
    reg seen1 = 1'b0, seen2 = 1'b0;
    always @(posedge clk) begin
        if (out_valid)  seen1 <= 1'b1;
        if (out_valid2) seen2 <= 1'b1;
    end

    function [6:0] adr(input [15:0] nn, input integer ii);
        adr = nn[6:0] - 7'd2 + ii[6:0];
    endfunction

    task run_ref(input [1:0] sel);   // sel[0] = channel, sel[1] = window2
        begin
            rd0 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 0)}];
            rd1 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 1)}];
            rd2 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 2)}];
            rd3 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 3)}];
            rd4 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 4)}];
            rd5 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 5)}];
            rmu = sel[1] ? mu2_i : mu_i;
            @(negedge clk); ref_start = 1'b1;
            @(negedge clk); ref_start = 1'b0;
            while (!rdone) @(negedge clk);
            @(negedge clk);
            exp[sel] = ry;
        end
    endtask

    initial begin
        bad = 0;
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (5) @(posedge clk);

        // fill the ring: 2 banks x 128, a deterministic pattern with sign and wrap
        for (i = 0; i < 256; i = i + 1)
            dut.ring[i] = (i * 7919 - 128 * 1000) - ((i & 1) ? 3000 : 0);
        dut.W0 = 16'd256; dut.W1 = 16'd256;

        // request both windows and run the four references
        @(negedge clk); win_go = 1'b1;
        @(negedge clk); win_go = 1'b0;
        run_ref(0); run_ref(1); run_ref(2); run_ref(3);

        // present at the next tick (the core computes during this gap)
        repeat (2400) @(negedge clk);
        @(negedge clk); tick = 1'b1;
        @(negedge clk); tick = 1'b0;
        repeat (20) @(negedge clk);

        if (out_l !== exp[0]) begin bad = bad + 1; $display("L1 %0d != %0d", out_l, exp[0]); end
        if (out_r !== exp[1]) begin bad = bad + 1; $display("R1 %0d != %0d", out_r, exp[1]); end
        if (out_l2 !== exp[2]) begin bad = bad + 1; $display("L2 %0d != %0d", out_l2, exp[2]); end
        if (out_r2 !== exp[3]) begin bad = bad + 1; $display("R2 %0d != %0d", out_r2, exp[3]); end
        if (!seen1 || !seen2) begin bad = bad + 1; $display("valid seen %0d %0d", seen1, seen2); end

        $display("RESULT: bad=%0d udf=%0d ovf=%0d late=%0d seen=%0d/%0d", bad, udf, ovf, late, seen1, seen2);
        if (bad == 0) $display("RESULT: PASS");
        else          $display("RESULT: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
