// T33 — interp_cascade sustained throughput: how many PCM samples per fs tick
// (2560 clk at 112.896 MHz) can the x128 cascade accept? The real dac_top offers
// two (L and R) per tick; if the answer is < 2 the pcm_sdm_chain starves.
`timescale 1ns/1ps
`default_nettype none

module tb_interp_rate;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;
    reg rst = 1'b1;

    reg in_valid = 1'b0, in_ch = 1'b0;
    reg signed [25:0] in_data = 26'sd0;
    wire in_ready, out_valid, out_ch;
    wire signed [25:0] out_data;

    interp_cascade #(.SCALE0(1)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch), .in_data(in_data),
        .gain(18'd105513), .in_ready(in_ready),
        .out_valid(out_valid), .out_ch(out_ch), .out_data(out_data), .out_ready(1'b1));

    integer nwin = 0, nin = 0, nout = 0, nout_l = 0, nout_r = 0, cyc = 0, first_in = -1;
    integer CYC = 200000;

    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        if (in_valid && in_ready) begin
            nin <= nin + 1;
            if (first_in < 0) first_in <= cyc;
        end
        if (out_valid) begin
            nout <= nout + 1;
            if (out_ch) nout_r <= nout_r + 1; else nout_l <= nout_l + 1;
        end
        // one 2560-clk window of streaming
        if (cyc % 2560 == 0) nwin <= nwin + 1;
    end

    always @(negedge clk) begin
        in_valid <= !rst && (cyc > 200);
        in_ch    <= nin[0];
        in_data  <= $signed({5'd0, nin[20:0]}) + 26'sd1000000;
    end

    initial begin
        repeat (5) @(posedge clk);
        rst <= 1'b0;
        repeat (CYC) @(posedge clk);
        $display("RESULT: %0d cycles, inputs %0d = %0d/1000 per 2560-clk tick, outputs %0d (L %0d R %0d)",
                 cyc, nin, (1000 * 2560 * nin) / cyc, nout, nout_l, nout_r);
        if ((1000 * 2560 * nin) / cyc >= 1999)
            $display("RESULT: PASS");
        else
            $display("RESULT: FAIL (cascade cannot take 2 PCM/tick)");
        $finish;
    end
endmodule

`default_nettype wire
