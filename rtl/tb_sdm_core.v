// Self-checking testbench: sdm_core.v vs golden_vectors_clean.txt
// rev C: the core is a 10-clock pipeline and ignores in_valid while busy, so the
// bench drives one vector, waits for the core's own out_valid, compares, and only
// then applies the next one. (The old bench drove a vector every clock and sampled
// the output one clock later - valid for the 1-cycle prototype, wrong since rev C.)
`timescale 1ns/1ps

module tb_sdm_core;

    reg                 clk = 0;
    reg                 rst = 1;
    reg                 in_valid = 0;
    reg  signed [28:0]  x_in = 0;

    wire signed [7:0]   k_out;
    wire                out_valid;

    sdm_core dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .x_in(x_in),
        .k_out(k_out), .out_valid(out_valid)
    );

    always #5 clk = ~clk;

    integer fd, r;
    reg [1023:0] vecname;
    integer n = 0, errors = 0, nz = 0, guard;
    integer xi, ki;
    reg signed [7:0] exp_k;

    initial begin
        if (!$value$plusargs("vec=%s", vecname))
            vecname = "golden_vectors_clean.txt";
        fd = $fopen(vecname, "r");
        if (fd == 0) begin
            $display("ERROR: cannot open %0s", vecname);
            $finish;
        end

        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fd)) begin
            r = $fscanf(fd, "%d %d\n", xi, ki);
            if (r == 2) begin
                @(negedge clk);
                x_in     = xi[28:0];
                in_valid = 1'b1;
                @(posedge clk);          // core latches in_valid on this edge
                @(negedge clk);
                in_valid = 1'b0;         // deassert away from the sampling edge

                // pipeline handshake: wait for this vector's out_valid
                guard = 0;
                while (!out_valid && guard < 64) begin
                    @(posedge clk);
                    #1;
                    guard = guard + 1;
                end
                if (guard >= 64) begin
                    $display("ERROR: no out_valid for vector %0d (core stuck)", n);
                    errors = errors + 1;
                    $finish;
                end

                exp_k = ki[7:0];
                if (k_out !== exp_k) begin
                    errors = errors + 1;
                    if (errors <= 10)
                        $display("MISMATCH n=%0d x=%0d got=%0d exp=%0d t=%0t",
                                 n, xi, k_out, exp_k, $time);
                end
                if (k_out != 0) nz = nz + 1;
                n = n + 1;
            end
        end

        @(negedge clk);
        in_valid = 1'b0;
        @(posedge clk);
        #1;

        $display("vectors=%0d  mismatches=%0d  nonzero_k=%0d", n, errors, nz);
        if (errors == 0) $display("RESULT: PASS (bit-exact, %0d vectors, file %0s)", n, vecname);
        else             $display("RESULT: FAIL");
        $finish;
    end

endmodule
