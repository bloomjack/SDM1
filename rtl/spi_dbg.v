`default_nettype none
module spi_dbg(input wire clk, output wire [7:0] j3_out);
    wire gw_gnd=1'b0; wire clk25, pll_lock;
    PLLA pll_i(.LOCK(pll_lock),.CLKOUT0(clk25),.CLKOUT1(),.CLKOUT2(),.CLKOUT3(),.CLKOUT4(),.CLKOUT5(),.CLKOUT6(),.CLKFBOUT(),.MDRDO(),
      .CLKIN(clk),.CLKFB(gw_gnd),.RESET(gw_gnd),.PLLPWD(gw_gnd),.RESET_I(gw_gnd),.RESET_O(gw_gnd),
      .PSSEL({3{gw_gnd}}),.PSDIR(gw_gnd),.PSPULSE(gw_gnd),.SSCPOL(gw_gnd),.SSCON(gw_gnd),
      .SSCMDSEL({6{gw_gnd}}),.SSCMDSEL_FRAC({3{gw_gnd}}),.MDCLK(gw_gnd),.MDOPC({2{gw_gnd}}),.MDAINC(gw_gnd),.MDWDI({8{gw_gnd}}));
    defparam pll_i.FCLKIN="50"; defparam pll_i.CLKFB_SEL="INTERNAL";
    defparam pll_i.MDIV_SEL=20; defparam pll_i.ODIV0_SEL=40; defparam pll_i.CLKOUT0_EN="TRUE";
    reg [1:0] lock_s; wire rst=~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};
    wire pd_n, cs_n, sclk, mosi, done;
    spi_init #(.HP(4)) spi(.clk(clk25),.rst(rst),.pd_n(pd_n),.cs_n(cs_n),.cclk(sclk),.cdti(mosi),.done(done));
    assign j3_out[0]=pd_n; assign j3_out[1]=cs_n; assign j3_out[2]=sclk; assign j3_out[3]=mosi;
    assign j3_out[4]=pll_lock; assign j3_out[5]=done; assign j3_out[6]=1'b0; assign j3_out[7]=1'b1;
endmodule
`default_nettype wire