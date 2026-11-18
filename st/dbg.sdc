create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {clk}]
create_clock -name clk25 -period 40 [get_nets {clk25}]

