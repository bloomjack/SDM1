// P3 step 1: the servo's second-window outputs n2_o/mu2_o must be the slices of
// phi + R/2 (preset: W_est + R0/2), i.e. the same encoding as n_o/mu_o one half
// step later. Checks every win_go after lock; the phase is captured hierarchically.
`timescale 1ns/1ps
`default_nettype none

module tb_servo_win;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;

    reg rst = 1'b1, frame = 1'b0, tick = 1'b0;
    wire win_go, run, locked, geared, rate_ok, timeout;
    wire [15:0] n_o, n2_o;
    wire [23:0] mu_o, mu2_o;
    wire signed [55:0] e_o, R_o;
    wire [35:0] dpc_o;

    asrc_servo #(.ACQ_LOG2(9)) dut (
        .clk(clk), .rst(rst), .frame(frame), .tick(tick),
        .win_go(win_go), .n_o(n_o), .mu_o(mu_o), .n2_o(n2_o), .mu2_o(mu2_o),
        .run(run), .locked(locked), .geared(geared), .rate_ok(rate_ok), .timeout(timeout),
        .e_o(e_o), .R_o(R_o), .dpc_o(dpc_o)
    );

    reg signed [55:0] phi_c, R_c, R0_c, wk_c;
    reg pre_c, win_q, win_qq;
    wire signed [55:0] w2x = (pre_c ? wk_c : phi_c) + ((pre_c ? R0_c : R_c) >>> 1);
    integer checks = 0, bad = 0;

    always @(posedge clk) begin
        win_q  <= win_go;
        win_qq <= win_q;
        if (win_go) begin
            phi_c <= $signed(dut.phi);
            R_c   <= dut.R;
            R0_c  <= $signed(dut.R0);
            wk_c  <= $signed(dut.wk_r);
            pre_c <= dut.preset_tick;
        end
        if (win_q) begin
            if ((n2_o !== w2x[55:40]) || (mu2_o !== w2x[39:16])) begin
                bad = bad + 1;
                if (bad < 6)
                    $display("MISMATCH n2=%0d mu2=%0d phi=%h R=%h pre=%0d",
                             n2_o, mu2_o, phi_c, R_c, pre_c);
            end
            checks = checks + 1;
        end
    end

    integer i;
    initial begin
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (20) @(posedge clk);
        for (i = 0; i < 700; i = i + 1) begin
            @(negedge clk);
            frame <= 1'b1; tick <= 1'b1;
            @(negedge clk);
            frame <= 1'b0; tick <= 1'b0;
            repeat (2558) @(negedge clk);
        end
        repeat (200) @(negedge clk);
        $display("RESULT: win_go_checks=%0d bad=%0d locked=%0d run=%0d", checks, bad, locked, run);
        if ((bad == 0) && (checks > 50)) $display("RESULT: PASS");
        else                                        $display("RESULT: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
