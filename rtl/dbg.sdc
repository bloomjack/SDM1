create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {clk}]
create_clock -name clk25 -period 40 [get_nets {clk25}]
# ---------------------------------------------------------------------------
# sdm_core datapath is multi-cycle: its state registers update only when
# in_valid is high (one sample per ~hundreds of clk25 in the debug build,
# 20 cycles at 112.896 MHz in the final design). The deep combinational path
# interp-out -> conversion -> 3 biquad sections -> state reg is therefore not
# a single-cycle path.
set_multicycle_path 8 -setup -to [get_pins {chain/core0/*/D}]
set_multicycle_path 7 -hold  -to [get_pins {chain/core0/*/D}]
set_multicycle_path 8 -setup -to [get_pins {chain/core1/*/D}]
set_multicycle_path 7 -hold  -to [get_pins {chain/core1/*/D}]