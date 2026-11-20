// Self-checking testbench: interp_cascade vs interp_in.txt / interp_out.txt (Q1.27)
`timescale 1ns/1ps

module tb_interp;
    reg clk = 0;
    always #5 clk = ~clk;

    reg                rst = 1;
    reg                in_valid = 0;
    reg signed [25:0]  in_data = 0;
    wire               in_ready;
    wire               out_valid;
    wire signed [25:0] out_data;
    wire               out_ready = 1'b1;

    interp_cascade #(.SCALE0(0)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(1'b0), .in_data(in_data),
    .gain(18'd87556), .in_ready(in_ready),
        .out_valid(out_valid), .out_ch(), .out_data(out_data), .out_ready(out_ready)
    );

    integer fi, fo, r;
    integer xi, yi;
    integer n_in = 0, n_out = 0, errors = 0;
    reg in_done = 0;

    initial begin
        fi = $fopen("interp_in.txt", "r");
        fo = $fopen("interp_out.txt", "r");
        if (fi == 0 || fo == 0) begin
            $display("ERROR: cannot open interp_in.txt / interp_out.txt");
            $finish;
        end
        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fi)) begin
            r = $fscanf(fi, "%d\n", xi);
            if (r == 1) begin
                while (!in_ready) @(negedge clk);
                in_valid = 1'b1;
                in_data  = xi[25:0];
                @(negedge clk);
                in_valid = 1'b0;
                n_in = n_in + 1;
            end
        end
        in_done = 1;
    end

    integer fg;
    initial fg = $fopen("got.txt", "w");
    always @(negedge clk) begin
        if (!rst && out_valid) begin
            $fwrite(fg, "%0d\n", out_data);
            r = $fscanf(fo, "%d\n", yi);
            if (r != 1) begin
                $display("MISMATCH: extra output #%0d (%0d)", n_out, out_data);
                errors = errors + 1;
            end else if (out_data !== yi[25:0]) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("MISMATCH out #%0d par=%0d: got %0d exp %0d", n_out, n_out % 2, out_data, yi);
            end
            n_out = n_out + 1;
        end
    end

    initial begin
        wait (in_done);
        wait (n_out >= 32768);
        #100;
        $display("inputs=%0d outputs=%0d mismatches=%0d", n_in, n_out, errors);
        if (errors == 0 && n_in == 256 && n_out == 32768)
            $display("RESULT: PASS (bit-exact x128 cascade)");
        else
            $display("RESULT: FAIL");
        $finish;
    end

    initial begin
        #20000000;
        $display("TIMEOUT: inputs=%0d outputs=%0d errors=%0d", n_in, n_out, errors); $display("states: %0d %0d %0d %0d %0d %0d %0d", dut.s0.st, dut.s1.st, dut.s2.st, dut.s3.st, dut.s4.st, dut.s5.st, dut.s6.st);
        $finish;
    end
endmodule
