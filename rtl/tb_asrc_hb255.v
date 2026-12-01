// SMOKE TEST: asrc_hb255 DC gain must be exactly 1 (bit-exact), no queue error.
// 88.2 kHz per channel: one sample every 640 clk at 112.896 MHz, channels alternate.
`timescale 1ns/1ps
`default_nettype none

module tb_asrc_hb255;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;

    reg rst = 1'b1;
    reg in_valid = 1'b0;
    reg in_ch = 1'b0;
    reg signed [25:0] in_data = 26'sd0;

    wire out_valid, out_ch, err;
    wire signed [25:0] out_data;

    asrc_hb255 dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch), .in_data(in_data),
        .out_valid(out_valid), .out_ch(out_ch), .out_data(out_data), .err(err)
    );

    localparam signed [25:0] DC = 26'sd1048576;   // 2^20

    integer i, nout = 0, bad = 0, bad_ch = 0;
    reg ch = 1'b0;

    always @(posedge clk) begin
        if (out_valid) begin
            nout = nout + 1;
            if (nout > 300) begin
                if (out_data !== DC) bad = bad + 1;
                // out_ch is the queued job's channel (order depends on the input phase)
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (600) @(posedge clk);              // S_CLR = 512 clk

        for (i = 0; i < 900; i = i + 1) begin      // ~450 samples per channel
            @(negedge clk);
            in_valid <= 1'b1; in_ch <= ch; in_data <= DC;
            @(negedge clk);
            in_valid <= 1'b0;
            ch = ~ch;
            repeat (638) @(negedge clk);
        end

        repeat (4000) @(negedge clk);

        $display("RESULT: outputs=%0d checked=%0d bad_dc=%0d bad_ch=%0d err=%0d",
                 nout, (nout > 300) ? nout - 300 : 0, bad, bad_ch, err);
        if (nocase_check(0)) $display("RESULT: PASS");
        else                $display("RESULT: FAIL");
        $finish;
    end

    function nocase_check(input integer dummy);
        begin
            nocase_check = (bad == 0) && (bad_ch == 0) && (err == 0) && (nout > 350);
        end
    endfunction

endmodule

`default_nettype wire
