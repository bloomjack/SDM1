#!/bin/sh
# ASRC rev B regression (verifier). Run from this directory.
set -e
python3 asrc_model.py --selftest | grep -E "hb stage|ramp"
for s in 1 2 3; do
  iverilog -g2012 -DST=$s -DGIN=\"golden/hb${s}_in.txt\" -DGOUT=\"golden/hb${s}_out.txt\" -o hb$s.vvp tb_asrc_hb.v asrc_hb.v asrc_coef_$s.v
  vvp -n hb$s.vvp | grep -E "asrc_hb|RESULT"
done
iverilog -g2012 -o lag.vvp tb_asrc_lag.v asrc_lag.v asrc_lag_coef.v && vvp -n lag.vvp | grep -E "errors|RESULT"
iverilog -g2012 -o pdA.vvp tb_pd.v asrc_pd_revA.v && vvp -n pdA.vvp | head -1
iverilog -g2012 -o pd2.vvp tb_pd2.v asrc_pd.v && vvp -n pd2.vvp | grep -v finish
