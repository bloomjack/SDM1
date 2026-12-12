create_clock -name sys_clk -period 44.29 -waveform {0 22.145} [get_ports {clk}]
create_clock -name clk25 -period 8.858 [get_nets {u_dac/clk25}]

# Release configuration (dac.gprj, top = dac_rel_top): the PLL and its nets are one level
# down (u_dac/...), so the clock is created on the hierarchical net. The bench project
# (dac_bench.gprj, top = dac_top) uses i2s.sdc with the flat name `clk25`.
#
# rev H7b (verifier F3): create_clock models an ideal clock; the PLL output jitter is not in
# the slack. 0.150 ns is a working estimate from the GW5A datasheet for this configuration -
# with it the gate means "TNS = 0 including jitter", not "Fmax >= 112.892 on an ideal clock".
# Effective setup period = 8.858 - 0.150 = 8.708 ns -> required Fmax ~114.836 MHz.
set_clock_uncertainty 0.150 -setup -from [get_clocks {clk25}] -to [get_clocks {clk25}]

# LA/debug pins (J3.1-8 echo, J3.6-8 status, J3.33-40 taps) are slow or non-critical:
# no output-delay constraints. SPI (CCLK/CDTI/CSN) runs at 4 MHz with large margin.
#
# MBD (J4/J6) is source-synchronous: BCK on mbd_l[0]/mbd_r[0], data on [1..7].
# Data is launched by clk25 at the BCK falling edge and the AK4499EX latches it on the
# BCK rising edge, 10 clk25 cycles later (BCK = clk25/20, 50% duty). Model that capture
# with a 10-cycle setup multicycle; the hold window is the next launch (9 cycles).
# Assumptions to replace with measured board data: board skew 0 +/- 1 ns, DAC tsu/th=5 ns.
# Real margin is ~88 ns (half a BCK period).
set_output_delay -clock clk25 -max 6.0 [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
set_output_delay -clock clk25 -min 0.0 [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
set_multicycle_path -setup 10 -to [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
set_multicycle_path -hold 9 -to [get_ports {mbd_l[1] mbd_l[2] mbd_l[3] mbd_l[4] mbd_l[5] mbd_l[6] mbd_l[7] mbd_r[1] mbd_r[2] mbd_r[3] mbd_r[4] mbd_r[5] mbd_r[6] mbd_r[7]}]
#
# I2S inputs (i2s_bck/i2s_lrck/i2s_din) are asynchronous to clk25 and pass a 3-FF
# synchronizer in asrc_rx_i2s (CDC by design). No input delay is meaningful; they are
# intentionally left unconstrained.
#
# Reset is a static control signal (PLL lock detector, asserted only after configuration).
# It is not a data path; STA should not time its high-fanout distribution.
set_false_path -from [get_nets {u_dac/lock_s[1]}]
