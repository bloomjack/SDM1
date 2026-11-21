// ============================================================================
//  tb_pcm_mon — drives pcm_mon with an interleaved 176.4 kHz stereo stream read
//  from a text file ("<ch> <24-bit value>" per line) and dumps the paired
//  44.1 kHz outputs ("<L> <R>" per line).  The expected values are computed by
//  chk_pcm_mon.py from hb_dec_coef.v with the same integer rounding as the RTL.
//
//  Usage:  vvp t_pcm_mon.vvp +IN=pcm_mon_in.txt +OUT=pcm_mon_out.txt
// ============================================================================
`timescale 1ns/1ps
module tb_pcm_mon;
    localparam integer CLK_PER_SAMPLE = 640;      // 112.896 MHz / 176.4 kHz

    reg clk = 0;
    always #4 clk = ~clk;                          // ~125 MHz, fast enough for the MAC

    reg rst = 1, in_valid = 0, in_ch = 0;
    reg signed [23:0] in_data = 0;
    wire out_valid, err;
    wire signed [23:0] out_l, out_r;

    pcm_mon dut (.clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch),
                 .in_data(in_data), .out_valid(out_valid), .out_l(out_l), .out_r(out_r),
                 .err(err));

    integer fin, fout, r, ch, val, nin = 0, nout = 0;
    reg [1023:0] fname_in, fname_out;

    initial begin
        if (!$value$plusargs("IN=%s", fname_in))   fname_in  = "pcm_mon_in.txt";
        if (!$value$plusargs("OUT=%s", fname_out)) fname_out = "pcm_mon_out.txt";
        fin  = $fopen(fname_in, "r");
        fout = $fopen(fname_out, "w");
        if (fin == 0) begin
            $display("ERROR: cannot open %0s", fname_in);
            $finish;
        end
        repeat (4) @(posedge clk);
        @(negedge clk) rst = 0;
        repeat (600) @(negedge clk);               // S_CLR is 512 clk: all inputs accepted
        begin : feed
            while (!$feof(fin)) begin
                r = $fscanf(fin, "%d %d\n", ch, val);
                if (r != 2) disable feed;           // EOF / partial line
                in_ch    = ch[0];
                in_data  = val[23:0];
                in_valid = 1;
                @(negedge clk);
                in_valid = 0;
                nin = nin + 1;
                repeat (CLK_PER_SAMPLE - 1) @(negedge clk);
            end
        end
        repeat (4 * CLK_PER_SAMPLE) @(negedge clk);
        $fclose(fout);
        $display("SAMPLES: in=%0d out_pairs=%0d err=%0b", nin, nout, err);
        $display("RESULT: DONE");
        $finish;
    end

    always @(negedge clk) if (!rst && out_valid) begin
        $fwrite(fout, "%0d %0d\n", out_l, out_r);
        nout = nout + 1;
    end
endmodule
