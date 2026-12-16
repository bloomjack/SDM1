create_clock -name sys_clk -period 44.29 -waveform {0 22.145} [get_ports {clk}]
create_clock -name clk25 -period 8.858 [get_nets {clk25}]

# dac_direct.gprj, top = dac_direct_top: flat hierarchy (no u_dac wrapper), so the PLL
# output and the lock register are top-level nets. 44.1 family (MCLK 22.5792 -> 112.896 MHz);
# the 48 family runs the same bitstream at 122.88 MHz (period 8.138 ns) and needs its own
# timing check before use.
set_clock_uncertainty 0.150 -setup -from [get_clocks {clk25}] -to [get_clocks {clk25}]

# MBD (J4/J6) is source-synchronous: BCK on mbd_l[0]/mbd_r[0], data on [1..7], launched on
# the BCK falling edge and latched by the AK4499EX on the rising edge 10 clk25 later.
set_output_delay -clock clk25 -max 6.0 [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
set_output_delay -clock clk25 -min 0.0 [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
set_multicycle_path -setup 10 -to [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
set_multicycle_path -hold 9 -to [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]

# I2S inputs are asynchronous to clk25 (3-FF synchronizer in asrc_rx_i2s): unconstrained.
# Reset (lock_s[1] = PLL lock detector) is static: not a data path.
set_false_path -from [get_nets {lock_s[1]}]
