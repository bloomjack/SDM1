// MBD serializer protocol test, MONO mode (STME=0) - the mode dac_top actually uses:
// one 7-bit code per BCK period, only L codes (k_valid = k_stb_l).
// The bench acts as the AK4499EX mono receiver: it samples MBD on every BCK rising
// edge and dumps the sequence for the Python checker (T9 in regression.py).
//
// The feeder runs at exactly one code per BCK period (2*HALF clk): this is the rate
// the real chain produces (128 codes per PCM on the MS=10 grid). The first BCK period
// after reset can be emitted before the first code is popped, so the checker searches
// a small alignment offset and then requires the whole 32768-code stream to match.
//
// Old version (stereo DDR: L on the low half, R on the high half) tested a mode that
// mbd_out no longer implements, so it was red for reasons unrelated to the RTL.
`timescale 1ns/1ps

module tb_mbd_out;
    localparam integer HALF = 2;         // product value is 10; 2 keeps the sim short
    localparam integer LRCK_BCK = 128;
    localparam integer GAP = 2 * HALF;   // clocks per BCK period

    reg clk = 0;
    always #5 clk = ~clk;

    reg        rst = 1;
    reg        k_valid = 0;
    reg        k_ch = 0;
    reg signed [7:0] k_code = 0;
    wire       k_ready;
    wire       bck, lrck;
    wire signed [6:0] mbd;

    mbd_out #(.HALF(HALF), .LRCK_BCK(LRCK_BCK)) dut (
        .clk(clk), .rst(rst), .k_valid(k_valid), .k_ch(k_ch), .k_code(k_code),
        .k_ready(k_ready), .bck(bck), .lrck(lrck), .mbd(mbd)
    );

    reg signed [7:0] kl [0:32767];
    integer i, nl = 0, fi, r, yi, stalls = 0;
    integer fl;
    integer seen = 0, wr = 0;

    always @(posedge clk) if (!rst) begin
        if (k_valid) seen = seen + 1;
        if (k_valid && !dut.full) wr = wr + 1;
    end

    initial begin
        fi = $fopen("k_l_exp.txt", "r");
        for (i = 0; i < 32768; i = i + 1) begin r = $fscanf(fi, "%d\n", yi); kl[i] = yi[7:0]; end
        $fclose(fi);

        fl = $fopen("mbd_rx_l.txt", "w");

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        for (i = 0; i < 32768; i = i + 1) begin
            while (!k_ready) begin @(negedge clk); stalls = stalls + 1; end
            k_ch    = 1'b0;
            k_code  = kl[i];
            k_valid = 1'b1;
            @(negedge clk);
            k_valid = 1'b0;
            repeat (GAP - 1) @(negedge clk);   // one code per BCK period
        end
        k_valid = 0;
        repeat (8) @(negedge clk);             // let the last slot drain
        $fclose(fl);
        $display("fed=%0d rx=%0d stalls=%0d writes=%0d", i, nl, stalls, wr);
        $finish;
    end

    // mono receiver: the code is valid for the whole BCK period, latch on the rise
    reg prev_bck = 1'b1;
    always @(negedge clk) begin
        if (!rst && (bck !== prev_bck)) begin
            prev_bck = bck;
            if (bck == 1'b1) begin
                $fdisplay(fl, "%0d", mbd);
                nl = nl + 1;
            end
        end
    end

    initial begin
        #20000000;
        $display("TIMEOUT rx=%0d", nl);
        $finish;
    end
endmodule
