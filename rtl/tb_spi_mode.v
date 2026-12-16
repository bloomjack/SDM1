// SPI init test: fixed dual-mono. The same 4-frame MONO sequence (02H/01H/00H/00H+MUTEN)
// must be written to chip A (CSN J3.18) and then to chip B (CSN J5.5).
// The bench decodes the 16-bit command frames (MSB first, latched on CCLK rise) per CSN.
// T26 in regression.py. HP/PDN shortened for simulation only; the command bytes are
// the product values.
`timescale 1ns/1ps

module tb_spi_mode;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;

    wire pd, cs_a, cs_b, sclk, mosi, done;

    spi_init #(.HP(2), .PDN_LO(10), .PDN_HI(50)) dut (
        .clk(clk), .rst(rst),
        .pd_n(pd), .cs_n(cs_a), .cs_n_b(cs_b), .sclk(sclk), .mosi(mosi), .done(done)
    );

    reg [15:0] sh = 16'd0;
    reg [15:0] fa [0:3];
    reg [15:0] fb [0:3];
    integer na = 0, nb = 0;
    reg sta = 1'b0, stb = 1'b0;

    always @(negedge cs_a) begin sta <= 1'b1; sh <= 16'd0; end
    always @(negedge cs_b) begin stb <= 1'b1; sh <= 16'd0; end
    always @(posedge sclk) if (!cs_a || !cs_b) sh <= {sh[14:0], mosi};
    always @(posedge cs_a) if (sta) begin fa[na] <= sh; na <= na + 1; end
    always @(posedge cs_b) if (stb) begin fb[nb] <= sh; nb <= nb + 1; end

    reg oka, okb;

    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;
        while (!done) @(posedge clk);
        oka = (na == 4) && (fa[0] == 16'h0240) && (fa[1] == 16'h0100) &&
              (fa[2] == 16'h00A0) && (fa[3] == 16'h00A1);
        okb = (nb == 4) && (fb[0] == 16'h0240) && (fb[1] == 16'h0100) &&
              (fb[2] == 16'h00A0) && (fb[3] == 16'h00A1);
        $display("CHIP-L n=%0d frames %04h %04h %04h %04h  %s", na,
                 fa[0], fa[1], fa[2], fa[3], oka ? "PASS" : "FAIL");
        $display("CHIP-R n=%0d frames %04h %04h %04h %04h  %s", nb,
                 fb[0], fb[1], fb[2], fb[3], okb ? "PASS" : "FAIL");
        $display("RESULT: %s", (oka && okb) ? "PASS" : "FAIL");
        $finish;
    end

    initial begin
        #2000000;
        $display("TIMEOUT na=%0d nb=%0d done=%0d", na, nb, done);
        $display("RESULT: FAIL");
        $finish;
    end
endmodule
