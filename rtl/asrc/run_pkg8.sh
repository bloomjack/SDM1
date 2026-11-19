#!/bin/sh
# Run from rtl/asrc of package 8 after copying these files there (asrc_top.v = rev 2a).
set -e
S="asrc_hb.v asrc_lag.v asrc_coef_1.v asrc_coef_2.v asrc_coef_3.v asrc_coef_4.v asrc_lag_coef.v"
for o in 0 4294966296; do
  iverilog -g2012 -DOFS=$o -o chk$o.vvp tb_asrc_top_chk.v asrc_top.v $S && vvp -n chk$o.vvp | grep -E "asrc_top|RESULT"
done
# A1 demo: package rev 2 started 1000 dense samples before the 2^32 wrap
sed 's/asrc_top #(.OFS(`OFS))/asrc_top/' tb_asrc_top_chk.v > tb_rev2.v
iverilog -g2012 -DOFS=4294966296 -o rev2w.vvp tb_rev2.v asrc_top_rev2_wrap_demo.v $S && vvp -n rev2w.vvp | grep -E "asrc_top|RESULT|MISMATCH"
python3 servo_sim.py
