create_clock -name sys_clk -period 44.29 -waveform {0 22.145} [get_ports {clk}]
create_clock -name clk25 -period 8.858 [get_nets {clk25}]
