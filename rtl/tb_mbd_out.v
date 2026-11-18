// MBD serializer protocol test: feeds known L/R code streams, acts as an
// AK4499EX stereo-DDR receiver (samples MBD at every BCK edge, L on the low
// half, R on the high half) and dumps what it received for a Python checker.
`timescale 1ns/1ps

module tb_mbd_out;
    localparam integer HALF = 2;
    localparam integer LRCK_BCK = 128;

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

    reg signed [7:0] kl [0:40000];
    reg signed [7:0] kr [0:40000];
    integer i, nl = 0, nr = 0, fi, r, yi;
    integer fl, fr;

    initial begin
        fi = $fopen("k_l_exp.txt", "r");
        for (i = 0; i < 32768; i = i + 1) begin r = $fscanf(fi, "%d\n", yi); kl[i] = yi[7:0]; end
        $fclose(fi);
        fi = $fopen("k_r_exp.txt", "r");
        for (i = 0; i < 32768; i = i + 1) begin r = $fscanf(fi, "%d\n", yi); kr[i] = yi[7:0]; end
        $fclose(fi);

        fl = $fopen("mbd_rx_l.txt", "w");
        fr = $fopen("mbd_rx_r.txt", "w");

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        // paced feeder: one code per 2 clocks (the serializer drains 2 codes per
        // 4-clock BCK period). The serializer stalls on an empty slot instead of
        // inserting silence, so both streams stay exact.
        for (i = 0; i < 32768; i = i + 1) begin
            k_valid = 1'b1; k_ch = 1'b0; k_code = kl[i];
            @(negedge clk);
            k_valid = 1'b0;
            @(negedge clk);
            k_valid = 1'b1; k_ch = 1'b1; k_code = kr[i];
            @(negedge clk);
            k_valid = 1'b0;
            @(negedge clk);
        end
        k_valid = 0;
        #100000;
        $fclose(fl); $fclose(fr);
        $display("fed=%0d  rxL=%0d  rxR=%0d", i, nl, nr);
        $finish;
    end

    // AK4499EX stereo-DDR receiver: one code per BCK edge
    reg prev_bck = 1'b1;   // so the first falling edge is detected
    always @(negedge clk) begin
        if (!rst && (bck !== prev_bck)) begin
            if (bck == 1'b0) begin
                $fdisplay(fl, "%0d", mbd);
                nl = nl + 1;
            end else begin
                $fdisplay(fr, "%0d", mbd);
                nr = nr + 1;
            end
            prev_bck = bck;
        end
    end

    initial begin
        #40000000;
        $display("TIMEOUT rxL=%0d rxR=%0d", nl, nr);
        $finish;
    end
endmodule
