#!/bin/sh
# Put into the package-16 directory (asrc_core_t/hb3s/lag/rx/coef files) and run. ~10 min.
S="asrc_core_t.v asrc_servo.v asrc_hb3s.v asrc_lag.v asrc_lag_coef.v asrc_coef_1.v asrc_coef_2.v asrc_coef_3.v asrc_coef_4.v"
F="asrc_feeder.v asrc_rx_i2s.v $S"
sed 's#golden_tick/#golden_tick_441/#g' tb_asrc_tick.v > tb_t441.v
iverilog -g2012 -o a.vvp tb_asrc_tick.v $S && iverilog -g2012 -o b.vvp tb_t441.v $S
iverilog -g2012 -DGAP0=2000 -DGAPN=40 -DNTICK=4300 -o c.vvp tb_asrc_tick.v $S
iverilog -g2012 -DFS=48000.0 -DOUTF='"fo48.txt"' -o d.vvp tb_feeder.v $F
iverilog -g2012 -DFS=44100.0 -DOUTF='"fo44.txt"' -o e.vvp tb_feeder.v $F
iverilog -g2012 -DFS=192000.0 -DOOR -DOUTF='"fo192.txt"' -o f.vvp tb_feeder.v $F
echo "== servo rev B bit-exact: 48k+100ppm / 44.1k-250ppm / stream gap"
vvp -n a.vvp | grep -E "tick test|RESULT"; vvp -n b.vvp | grep -E "tick test|RESULT"; vvp -n c.vvp | grep -E "gap test|RESULT"
echo "== feeder rev B integration (real async I2S): 48k / 44.1k / 192k (must stay muted)"
vvp -n d.vvp | grep -E "^feeder|RESULT"; vvp -n e.vvp | grep -E "^feeder|RESULT"; vvp -n f.vvp | grep -E "^OOR|RESULT"
