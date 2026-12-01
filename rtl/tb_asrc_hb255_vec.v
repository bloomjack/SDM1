// T29: asrc_hb255 vs the exact model. Plays hb255_in.txt at the 88.2 kHz cadence
// and compares every output (channel + 26-bit code) with hb255_exp.txt.
`timescale 1ns/1ps
`default_nettype none

module tb_asrc_hb255_vec;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;

    reg rst = 1'b1, in_valid = 1'b0, in_ch = 1'b0;
    reg signed [25:0] in_data = 26'sd0;
    wire out_valid, out_ch, err;
    wire signed [25:0] out_data;

    asrc_hb255 dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch), .in_data(in_data),
        .out_valid(out_valid), .out_ch(out_ch), .out_data(out_data), .err(err)
    );

    integer fi, fe, rc, ch, dat, ech, edat;
    integer n_in = 0, n_out = 0, bad = 0, miss = 0;

    always @(posedge clk) begin
        if (out_valid) begin
            n_out = n_out + 1;
            rc = $fscanf(fe, "%d %d\n", ech, edat);
            if (rc != 2) miss = miss + 1;
            else if ((out_ch !== ech[0]) || (out_data !== edat)) bad = bad + 1;
        end
    end

    initial begin
        fi = $fopen("hb255_in.txt", "r");
        fe = $fopen("hb255_exp.txt", "r");
        if (fi == 0 || fe == 0) begin
            $display("RESULT: FAIL (vector files missing)"); $finish;
        end
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (600) @(posedge clk);

        while (!$feof(fi)) begin
            rc = $fscanf(fi, "%d %d\n", ch, dat);
            if (rc == 2) begin
                n_in = n_in + 1;
                @(negedge clk);
                in_valid <= 1'b1; in_ch <= ch[0]; in_data <= dat;
                @(negedge clk);
                in_valid <= 1'b0;
                repeat (638) @(negedge clk);
            end
        end
        repeat (8000) @(negedge clk);          // drain the last queued jobs

        rc = $fscanf(fe, "%d %d\n", ech, edat);   // must be EOF now
        if (rc == 2) miss = miss + 1;

        $display("RESULT: in=%0d out=%0d bad=%0d miss=%0d err=%0d", n_in, n_out, bad, miss, err);
        if ((bad == 0) && (miss == 0) && (err == 0) && (n_out > 0)) $display("RESULT: PASS");
        else                                                          $display("RESULT: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
