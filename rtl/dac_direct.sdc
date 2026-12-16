# dac_direct.gprj, top = dac_direct_top (ASRC-free path).
# Two clock families share one bitstream:
#   clk  (MCLK): 22.5792 MHz (44.1 family) or 24.576 MHz (48 family)  -> worst case 24.576
#   clk_sys    : 5 x MCLK = 112.896 or 122.88 MHz = 2560 x fs_out      -> worst case 122.88
create_clock -name sys_clk -period 40.69 -waveform {0 20.345} [get_ports {clk}]
create_clock -name clk_sys -period 8.138 [get_nets {clk_sys}]

set_clock_uncertainty 0.150 -setup -from [get_clocks {clk_sys}] -to [get_clocks {clk_sys}]

# MBD pins (J4/J6): BCK = MCLK/4 and all 7 data bits are launched from sys_clk (MCLK)
# output FFs; data changes on the BCK falling edge and the AK4499EX latches on the
# rising edge 2 MCLK later (81.4 ns @24.576).  Output delays are small vs MCLK.
set_output_delay -clock sys_clk -max 6.0 [get_ports {mbd_l[0] mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[0] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
set_output_delay -clock sys_clk -min 0.0 [get_ports {mbd_l[0] mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[0] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]

# CDC between the PLL domain and MCLK: mbd codes + code_tog and the lock reset cross
# through the toggle + 2-FF synchroniser (fixed 5:1 ratio, data held 4 MCLK periods).
set_false_path -from [get_clocks {clk_sys}] -to [get_clocks {sys_clk}]
set_false_path -from [get_clocks {sys_clk}] -to [get_clocks {clk_sys}]

# I2S inputs are asynchronous to clk_sys (3-FF synchroniser in asrc_rx_i2s): unconstrained.
# Reset (lock_s[1] = PLL lock detector) is static: not a data path.
set_false_path -from [get_nets {lock_s[1]}]
