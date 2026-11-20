// ============================================================================
//  tb_asrc_fd — DC gain invariant for the ASRC v2 core
//
//  For a constant input y = DC * (sum of the phase's coefficients) / 2^17 and the
//  coefficients sum to 2^17, so every phase and every kernel must reproduce the
//  constant. This catches address arithmetic, phase interpolation and pipeline
//  timing - the failures that leave the core silent or noisy on hardware.
// ============================================================================
`timescale 1ns/1ps

module tb_asrc_fd;
    localparam signed [25:0] DC = 26'sd8388608;   // 0.25 of full scale in Q1.25

    reg clk = 0;
    always #4.429 clk = ~clk;

    reg                rst = 1;
    reg                wr_en = 0;
    reg                wr_ch = 0;
    reg signed [25:0]  wr_data = 0;
    reg                start = 0;
    reg                ch = 0;
    reg  [1:0]         ksel = 0;
    reg  [8:0]         n0 = 0;
    reg  [7:0]         mu_q = 0;

    wire signed [25:0] out_data;
    wire               out_valid, busy;

    asrc_fd dut (.clk(clk), .rst(rst), .wr_en(wr_en), .wr_ch(wr_ch), .wr_data(wr_data),
                 .start(start), .ch(ch), .ksel(ksel), .n0(n0), .mu_q(mu_q),
                 .out_data(out_data), .out_valid(out_valid), .busy(busy));

    integer errors = 0;
    integer k, p, f, i;

    reg signed [25:0] y;
    reg ok;

    task one_output(input [1:0] ks, input [7:0] mu, output signed [25:0] yy, output o);
        begin
            ksel  = ks;
            mu_q  = mu;
            n0    = 9'd0;
            ch    = 1'b0;
            @(negedge clk); start = 1'b1;
            @(negedge clk); start = 1'b0;
            i = 0;
            while ((out_valid !== 1'b1) && (i < 4000)) begin
                @(posedge clk);
                i = i + 1;
            end
            o  = (out_valid === 1'b1);
            yy = out_data;
            @(posedge clk);
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;

        for (i = 0; i < 260; i = i + 1) begin
            wr_en = 1; wr_ch = 0; wr_data = DC;
            @(negedge clk);
            wr_en = 0;
            @(negedge clk);
        end
        wr_en = 0;
        repeat (4) @(posedge clk);

        for (k = 0; k < 3; k = k + 1) begin
            for (p = 0; p < 16; p = p + 1) begin
                for (f = 0; f < 16; f = f + 5) begin
                    one_output(k[1:0], {p[3:0], f[3:0]}, y, ok);
                    if (f == 0)
                        $display("dbg k=%0d p=%0d acc_a=%0d acc_b=%0d y=%0d",
                                 k, p, dut.acc_a, dut.acc_b, y);
                    if (!ok) begin
                        $display("FAIL: no out_valid (ksel=%0d phase=%0d frac=%0d)", k, p, f);
                        errors = errors + 1;
                    end else if (^y === 1'bx) begin
                        $display("FAIL: X on the output (ksel=%0d phase=%0d frac=%0d)", k, p, f);
                        errors = errors + 1;
                    end else if (y > DC + 1024 || y < DC - 1024) begin
                        $display("FAIL: ksel=%0d phase=%0d frac=%0d -> y=%0d (expect %0d)",
                                 k, p, f, y, DC);
                        errors = errors + 1;
                    end
                end
            end
        end

        if (errors == 0)
            $display("RESULT: PASS (DC gain 1.000 for 3 kernels x 16 phases x 4 fractions)");
        else
            $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end

    initial begin
        #4000000;
        $display("RESULT: FAIL (timeout)");
        $finish;
    end
endmodule
