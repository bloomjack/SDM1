// Self-checking testbench: dt_chain (PCM -> gain -> interp x128 -> SDM) vs dt_model.py
`timescale 1ns/1ps

module tb_dt_chain;
    reg clk = 0;
    always #5 clk = ~clk;

    reg                rst = 1;
    reg                pcm_valid = 0;
    reg signed [23:0]  pcm = 0;
    wire               pcm_ready;
    wire signed [7:0]  k_out;
    wire               k_valid;

    dt_chain dut (
        .clk(clk), .rst(rst), .pcm_valid(pcm_valid), .pcm(pcm),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid)
    );

    integer fi, fo, r;
    integer xi, yi;
    integer n_in = 0, n_out = 0, errors = 0;
    reg in_done = 0;

    initial begin
        fi = $fopen("pcm_in.txt", "r");
        fo = $fopen("k_out_exp.txt", "r");
        if (fi == 0 || fo == 0) begin
            $display("ERROR: cannot open pcm_in.txt / k_out_exp.txt");
            $finish;
        end
        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fi)) begin
            r = $fscanf(fi, "%d\n", xi);
            if (r == 1) begin
                while (!pcm_ready) @(negedge clk);
                pcm_valid = 1'b1;
                pcm       = xi[23:0];
                @(negedge clk);
                pcm_valid = 1'b0;
                n_in = n_in + 1;
            end
        end
        in_done = 1;
    end

    always @(negedge clk) begin
        if (!rst && k_valid) begin
            r = $fscanf(fo, "%d\n", yi);
            if (r != 1) begin
                $display("extra k #%0d", n_out);
                errors = errors + 1;
            end else if (k_out !== yi[7:0]) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("MISMATCH k #%0d: got %0d exp %0d", n_out, k_out, yi);
            end
            n_out = n_out + 1;
        end
    end

    initial begin
        wait (in_done);
        wait (n_out >= 32768);
        #100;
        $display("pcm=%0d  k=%0d  mismatches=%0d", n_in, n_out, errors);
        if (errors == 0 && n_in == 256 && n_out == 32768)
            $display("RESULT: PASS (bit-exact PCM->gain->interp->SDM chain)");
        else
            $display("RESULT: FAIL");
        $finish;
    end

    initial begin
        #30000000;
        $display("TIMEOUT: pcm=%0d k=%0d errors=%0d", n_in, n_out, errors);
        $finish;
    end
endmodule
