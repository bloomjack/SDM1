// ============================================================================
//  tb_i2s_direct — ASRC-free input stage: I2S -> fs-ratio detector -> HB255 -> fs_out
//
//  Runtime plusargs:  +DIV=<clk25 per BCK>  +EDGE=<expected dsel: 1/2/3>
//    44.1 kHz family:  DIV=40 (x1), 20 (x2), 10 (x4)
//  A constant 24-bit word (VAL) is sent on both channels; the fs_out strobes must
//  reproduce it exactly (HB255 DC gain 1, bypass is transparent).
//  LOCK_FRAMES/UP_FRAMES are shortened here; the product defaults are 8 / 441.
// ============================================================================
`timescale 1ns/1ps
module tb_i2s_direct;
    parameter [23:0] VAL = 24'h100000;     // +0.125 FS

    integer div, exp_dsel;
    initial begin
        if (!$value$plusargs("DIV=%d", div))        div      = 40;
        if (!$value$plusargs("EDGE=%d", exp_dsel))  exp_dsel = 1;
    end

    reg clk = 0;
    always #4.429 clk = ~clk;              // 112.896 MHz

    reg rst = 1;
    reg bck = 0, lrck = 0, din = 0;
    reg [7:0] dcnt = 0;
    always @(posedge clk) begin
        if (dcnt >= div/2 - 1) begin dcnt <= 0; bck <= ~bck; end
        else dcnt <= dcnt + 8'd1;
    end

    reg [5:0] bitpos = 0;
    always @(negedge bck) begin
        if (bitpos == 6'd31) begin
            bitpos <= 6'd0; lrck <= ~lrck; din <= 1'b0;
        end else begin
            bitpos <= bitpos + 6'd1;
            din <= (bitpos < 6'd24) ? VAL[23 - bitpos] : 1'b0;
        end
    end

    wire signed [25:0] out_data;
    wire out_valid, out_ch, stream_ok, fs_ok, tmo, slot_err;
    wire [1:0] dsel;

    i2s_direct #(.DEGLITCH(0), .LOCK_FRAMES(4), .UP_FRAMES(16)) dut (
        .clk(clk), .rst(rst),
        .bck_i(bck), .lrck_i(lrck), .din_i(din),
        .out_data(out_data), .out_valid(out_valid), .out_ch(out_ch),
        .stream_ok(stream_ok), .dsel(dsel),
        .fs_ok(fs_ok), .timeout(tmo), .slot_err_o(slot_err)
    );

    integer n, lcnt, rcnt, bad, tmo_cnt;
    initial begin
        rst = 1;
        repeat (40) @(posedge clk);
        rst = 0;

        tmo_cnt = 0;
        while (!stream_ok && tmo_cnt < 4000000) begin @(posedge clk); tmo_cnt = tmo_cnt + 1; end
        if (!stream_ok) begin
            $display("FAIL: stream_ok did not rise (dsel=%0d fs_ok=%b tmo=%b slot_err=%b)",
                     dsel, fs_ok, tmo, slot_err);
            $display("RESULT: FAIL");
            $finish;
        end
        if (dsel !== exp_dsel[1:0]) begin
            $display("FAIL: dsel=%0d expected %0d", dsel, exp_dsel);
            $display("RESULT: FAIL");
            $finish;
        end

        // let the halfband history fill (255 taps, 2:1 / 4:1) before comparing
        begin : skip_hist
            integer sk;
            sk = 0;
            while (sk < 600 && tmo_cnt < 12000000) begin
                @(posedge clk);
                if (out_valid) sk = sk + 1;
                tmo_cnt = tmo_cnt + 1;
            end
        end

        lcnt = 0; rcnt = 0; bad = 0; tmo_cnt = 0;
        while ((lcnt < 32 || rcnt < 32) && tmo_cnt < 8000000) begin
            @(posedge clk);
            if (out_valid) begin
                if (out_data[25:2] !== VAL) begin
                    if (bad < 4) $display("  out=0x%h ch=%b (VAL=0x%h)", out_data, out_ch, VAL);
                    bad = bad + 1;
                end
                if (out_ch) rcnt = rcnt + 1; else lcnt = lcnt + 1;
            end
            tmo_cnt = tmo_cnt + 1;
        end
        if (lcnt < 32 || rcnt < 32) begin
            $display("FAIL: not enough strobes L=%0d R=%0d", lcnt, rcnt);
            $display("RESULT: FAIL");
        end else if (bad != 0) begin
            $display("FAIL: %0d of %0d samples differ from VAL", bad, lcnt + rcnt);
            $display("RESULT: FAIL");
        end else begin
            $display("PASS: dsel=%0d, L=%0d R=%0d strobes, value ok", dsel, lcnt, rcnt);
            $display("RESULT: PASS");
        end
        $finish;
    end
endmodule
