// Mono stimulus through the stereo chain: only channel 0 is fed, so the result
// must equal the single-channel golden model (k_l_exp.txt, 32768 codes).
`timescale 1ns/1ps

module tb_pcm_sdm_chain_mono;
    reg clk = 0;
    always #5 clk = ~clk;

    reg               rst = 1;
    reg               pcm_valid = 0;
    reg signed [23:0] pcm = 0;
    wire              pcm_ready;
    wire signed [7:0] k_out;
    wire              k_valid, k_ch;
    wire              dbg_iv, dbg_ich, dbg_v0, dbg_v1;
    wire signed [28:0] dbg_xint;

    pcm_sdm_chain #(.MS_DIV(12)) dut (
        .clk(clk), .rst(rst), .pcm_valid(pcm_valid), .pcm_ch(1'b0), .pcm(pcm), .gain(18'd105513),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(dbg_iv), .dbg_ich(dbg_ich), .dbg_xint(dbg_xint), .dbg_v0(dbg_v0), .dbg_v1(dbg_v1)
    );

    reg signed [7:0] exp_k [0:40000];
    integer fi, fo, r, i, xi, yi;
    integer n_in = 0, n_out = 0, err = 0;

    initial begin
        fi = $fopen("pcm_l.txt", "r");
        fo = $fopen("k_l_exp.txt", "r");
        if (fi == 0 || fo == 0) begin
            $display("ERROR: cannot open pcm_l.txt / k_l_exp.txt");
            $finish;
        end
        for (i = 0; i < 32768; i = i + 1) begin
            r = $fscanf(fo, "%d\n", yi);
            exp_k[i] = yi[7:0];
        end
        $fclose(fo);

        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fi)) begin
            r = $fscanf(fi, "%d\n", xi);
            if (r == 1) begin
                while (!pcm_ready) @(negedge clk);
                pcm_valid = 1'b1; pcm = xi[23:0];
                @(negedge clk);
                pcm_valid = 1'b0;
                n_in = n_in + 1;
            end
        end
    end

    always @(negedge clk) begin
        if (!rst && k_valid) begin
            if (k_ch !== 1'b0) begin
                err = err + 1;
                if (err <= 5) $display("unexpected R-channel k at #%0d", n_out);
            end
            if (k_out !== exp_k[n_out]) begin
                err = err + 1;
                if (err <= 10) $display("MISMATCH k #%0d got %0d exp %0d", n_out, k_out, exp_k[n_out]);
            end
            n_out = n_out + 1;
        end
    end

    initial begin
        #30000000;
        $display("pcm=%0d k=%0d errors=%0d", n_in, n_out, err);
        if (err == 0 && n_in == 256 && n_out == 32768)
            $display("RESULT: PASS (mono through stereo chain, bit-exact)");
        else
            $display("RESULT: FAIL");
        $finish;
    end
endmodule
