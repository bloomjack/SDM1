`timescale 1ns/1ps
// asrc_dec2 DC gain check at the real word rate: 192k words/channel/s
module tb_dec2_dc;
    reg clk = 0;
    always #4.429 clk = ~clk;

    localparam signed [25:0] DIN = 26'sd8388608;   // 0.25 of 2^25
    localparam integer GAP = 294;                  // 112.896M / (2*192k) clk per word, both ch interleaved

    reg rst = 1;
    reg in_valid = 0;
    reg signed [25:0] in_data = 0;
    reg in_ch = 0;
    wire out_valid;
    wire signed [25:0] out_data;
    wire out_ch;

    asrc_dec2 dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
                  .out_valid(out_valid), .out_data(out_data), .out_ch(out_ch), .out_ready(1'b1));

    integer n, k, g, cnt0 = 0, cnt1 = 0;
    integer sum0 = 0, sum1 = 0, min0 = 0, max0 = 0, min1 = 0, max1 = 0;
    reg skip = 1;

    initial begin
        repeat (20) @(posedge clk);
        @(negedge clk); rst = 0;
        for (n = 0; n < 3000; n = n + 1) begin
            for (k = 0; k < 2; k = k + 1) begin
                g = GAP;                       // one L/R pair per 2*GAP clocks
                while (g > 0) begin @(posedge clk); g = g - 1; end
                @(negedge clk);
                in_ch = k[0];
                in_data = DIN;
                in_valid = 1;
                @(negedge clk);
                in_valid = 0;
            end
            if (n == 2600) skip = 0;           // ignore the startup transient
        end
        repeat (4000) @(posedge clk);
        if (cnt0 > 0)
            $display("RESULT ch0 n=%0d mean=%0d min=%0d max=%0d (in=%0d)", cnt0, sum0/cnt0, min0, max0, DIN);
        if (cnt1 > 0)
            $display("RESULT ch1 n=%0d mean=%0d min=%0d max=%0d (in=%0d)", cnt1, sum1/cnt1, min1, max1, DIN);
        if (cnt0 > 0 && cnt1 > 0 && sum0/cnt0 == DIN && sum1/cnt1 == DIN)
            $display("RESULT DC GAIN = 1.000  PASS");
        else
            $display("RESULT DC GAIN MISMATCH  FAIL");
        $finish;
    end

    always @(posedge clk) if (out_valid && !skip) begin
        if (out_ch) begin
            if (cnt1 == 0) begin min1 = out_data; max1 = out_data; end
            if (out_data < min1) min1 = out_data;
            if (out_data > max1) max1 = out_data;
            sum1 = sum1 + out_data; cnt1 = cnt1 + 1;
        end else begin
            if (cnt0 == 0) begin min0 = out_data; max0 = out_data; end
            if (out_data < min0) min0 = out_data;
            if (out_data > max0) max0 = out_data;
            sum0 = sum0 + out_data; cnt0 = cnt0 + 1;
        end
    end
endmodule
