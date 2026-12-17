// Stereo testbench: pcm_sdm_chain vs dt_model_st.py (L and R channel-tagged streams)
`timescale 1ns/1ps

module tb_dt_st;
    reg clk = 0;
    always #5 clk = ~clk;

    reg               rst = 1;
    reg               pcm_valid = 0;
    reg               pcm_ch = 0;
    reg signed [23:0] pcm = 0;
    wire              pcm_ready;
    wire signed [7:0] k_out;
    wire              k_valid, k_ch;

    pcm_sdm_chain #(.MS_DIV(12)) dut (
        .clk(clk), .rst(rst), .pcm_valid(pcm_valid), .pcm_ch(pcm_ch), .pcm(pcm), .gain(18'd105513),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch)
    );

    reg signed [7:0] exp_l [0:40000];
    reg signed [7:0] exp_r [0:40000];
    integer fl, fr, fo_l, fo_r, r, i;
    integer xl, xr;
    integer nl = 0, nr = 0, err = 0;

    initial begin
        fl = $fopen("pcm_l.txt", "r");
        fr = $fopen("pcm_r.txt", "r");
        fo_l = $fopen("k_l_exp.txt", "r");
        fo_r = $fopen("k_r_exp.txt", "r");
        if (fl == 0 || fr == 0 || fo_l == 0 || fo_r == 0) begin
            $display("ERROR: cannot open vector files");
            $finish;
        end
        for (i = 0; i < 32768; i = i + 1) begin
            r = $fscanf(fo_l, "%d\n", xl); exp_l[i] = xl[7:0];
            r = $fscanf(fo_r, "%d\n", xr); exp_r[i] = xr[7:0];
        end
        $fclose(fo_l); $fclose(fo_r);

        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        // interleave: L sample, then R sample
        for (i = 0; i < 256; i = i + 1) begin
            r = $fscanf(fl, "%d\n", xl);
            while (!pcm_ready) @(negedge clk);
            pcm_ch = 1'b0; pcm = (r == 1) ? xl[23:0] : 24'sd0; pcm_valid = 1'b1;
            @(negedge clk); pcm_valid = 1'b0;

            r = $fscanf(fr, "%d\n", xr);
            while (!pcm_ready) @(negedge clk);
            pcm_ch = 1'b1; pcm = (r == 1) ? xr[23:0] : 24'sd0; pcm_valid = 1'b1;
            @(negedge clk); pcm_valid = 1'b0;
        end
    end

    always @(negedge clk) begin
        if (!rst && k_valid) begin
            if (k_ch) begin
                if (k_out !== exp_r[nr]) begin
                    err = err + 1;
                    if (err <= 10) $display("R MISMATCH #%0d got %0d exp %0d", nr, k_out, exp_r[nr]);
                end
                nr = nr + 1;
            end else begin
                if (k_out !== exp_l[nl]) begin
                    err = err + 1;
                    if (err <= 10) $display("L MISMATCH #%0d got %0d exp %0d", nl, k_out, exp_l[nl]);
                end
                nl = nl + 1;
            end
        end
    end

    initial begin
        #20000000;
        $display("L=%0d R=%0d errors=%0d", nl, nr, err);
        if (err == 0 && nl == 32768 && nr == 32768)
            $display("RESULT: PASS (stereo chain bit-exact)");
        else
            $display("RESULT: FAIL");
        $finish;
    end
endmodule
