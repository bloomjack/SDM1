// MBD serializer protocol test: FIXED DUAL-MONO.
//   bus A (L) and bus B (R), one 7-bit code per BCK period each; both codes are
//   held for the whole period and latched by the DAC on the rising edge.
// The producer feeds exactly one L and one R per BCK period (2 codes / 2*HALF clk):
// this is the rate the real chain produces (128 codes per PCM on the MS=10 grid).
// The first period after reset can precede the first popped pair, so the Python
// checker (T9) searches a small alignment offset and then requires the whole
// 32768-code stream to match on both buses.
`timescale 1ns/1ps

module tb_mbd_out;
    localparam integer HALF = 4;         // product is 10; 4 is the minimum for the 3-cycle FIFO read latency
    localparam integer LRCK_BCK = 128;

    reg clk = 0;
    always #5 clk = ~clk;

    reg        rst = 1;
    reg        k_valid = 0;
    reg        k_ch = 0;
    reg signed [7:0] k_code = 0;
    wire       k_ready;
    wire       bck, bck_b, lrck;
    wire signed [6:0] mbd_a, mbd_b;
    wire       ovf;

    mbd_out #(.HALF(HALF), .LRCK_BCK(LRCK_BCK)) dut (
        .clk(clk), .rst(rst),
        .k_valid(k_valid), .k_ch(k_ch), .k_code(k_code),
        .k_ready(k_ready), .bck(bck), .bck_b(bck_b), .lrck(lrck),
        .mbd(mbd_a), .mbd_b(mbd_b), .ovf(ovf)
    );

    reg signed [7:0] kl [0:32767];
    reg signed [7:0] kr [0:32767];
    integer i, r, yi, gl, gr;
    integer na = 0, nb = 0;
    integer fa, fb;

    initial begin
        gl = $fopen("k_l_exp.txt", "r");
        for (i = 0; i < 32768; i = i + 1) begin r = $fscanf(gl, "%d\n", yi); kl[i] = yi[7:0]; end
        $fclose(gl);
        gr = $fopen("k_r_exp.txt", "r");
        for (i = 0; i < 32768; i = i + 1) begin r = $fscanf(gr, "%d\n", yi); kr[i] = yi[7:0]; end
        $fclose(gr);

        fa = $fopen("mbd_rx_a.txt", "w");
        fb = $fopen("mbd_rx_b.txt", "w");

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        for (i = 0; i < 32768; i = i + 1) begin
            while (!k_ready) @(negedge clk);
            k_ch    = 1'b0;                     // L -> bus A
            k_code  = kl[i];
            k_valid = 1'b1;
            @(negedge clk);
            k_valid = 1'b0;
            repeat (HALF - 1) @(negedge clk);
            k_ch    = 1'b1;                     // R -> bus B
            k_code  = kr[i];
            k_valid = 1'b1;
            @(negedge clk);
            k_valid = 1'b0;
            repeat (HALF - 1) @(negedge clk);
        end
        k_valid = 0;
        repeat (10) @(negedge clk);              // let the last slots drain
        $fclose(fa); $fclose(fb);
        $display("fed=%0d busA=%0d busB=%0d ovf=%0d", i, na, nb, ovf);
        $finish;
    end

    reg prev = 1'b1;
    always @(negedge clk) if (!rst) begin
        prev <= bck;
        if (bck && !prev) begin
            $fdisplay(fa, "%0d", mbd_a);         // bus A = L
            $fdisplay(fb, "%0d", mbd_b);         // bus B = R
            na = na + 1;
            nb = nb + 1;
        end
    end

    initial begin
        #30000000;
        $display("TIMEOUT busA=%0d busB=%0d", na, nb);
        $finish;
    end
endmodule
