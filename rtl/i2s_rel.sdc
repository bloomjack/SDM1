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

# V-1: DAC output paths (BCK + MBD1..7 on J3.1-8 and J3.21-28).
# Purpose: make the clock-to-out paths visible in every STA report. Real DAC window is
# +-88.6 ns around the BCK rising edge (tMBS/tMBH = 5 ns), so the values below are only
# a reporting aid, not the datasheet requirement (see BENCH_CHECKLIST.md, V-4).
# Gowin's convention here: required = (period - setup) - max, i.e. max counts backwards from the
# capture edge; -5.0 keeps slack positive while still exposing clock-to-out in the report.
set_output_delay -clock clk25 -max -0.3 [get_ports {j3_out[0] j3_out[1] j3_out[2] j3_out[3] j3_out[4] j3_out[5] j3_out[6] j3_out[7] j3_hi[8] j3_hi[9] j3_hi[10] j3_hi[11] j3_hi[12] j3_hi[13] j3_hi[14] j3_hi[15]}]
set_output_delay -clock clk25 -min 0.0 [get_ports {j3_out[0] j3_out[1] j3_out[2] j3_out[3] j3_out[4] j3_out[5] j3_out[6] j3_out[7] j3_hi[8] j3_hi[9] j3_hi[10] j3_hi[11] j3_hi[12] j3_hi[13] j3_hi[14] j3_hi[15]}]

# Reset is a static control signal (PLL lock detector, asserted only after configuration).
# It is not a data path; STA should not time its high-fanout distribution.
set_false_path -from [get_nets {u_dac/lock_s[1]}]
