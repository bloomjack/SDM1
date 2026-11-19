#!/bin/sh
# Copy into the package-11 directory (it has golden/, tb_*, asrc_top.v, asrc_hb3_wrap.v, ROMs) and run.
for s in 1 2 3; do for bp in "" "-DBP"; do
  iverilog -g2012 $bp -DST=$s -DGIN="\"golden/hb${s}_in.txt\"" -DGOUT="\"golden/hb${s}_out.txt\"" -o h$s.vvp tb_asrc_hb_bp.v asrc_hb3.v asrc_hb3_wrap.v asrc_coef_$s.v
  echo -n "ST$s ${bp:-noBP}: "; vvp -n h$s.vvp | grep asrc_hb
done; done
iverilog -g2012 -o lag.vvp tb_asrc_lag.v asrc_lag.v asrc_lag_coef.v && echo -n "lag golden rev B : " && vvp -n lag.vvp | grep errors
for g in golden_lag_revA golden_lag_worst; do
  sed "s#golden/lag_#$g/lag_#" tb_asrc_lag.v > tb_lag_$g.v
  iverilog -g2012 -o l_$g.vvp tb_lag_$g.v asrc_lag.v asrc_lag_coef.v && echo -n "lag $g: " && vvp -n l_$g.vvp | grep errors
done
for o in 0 4294966296; do
  iverilog -g2012 -DOFS=$o -o top$o.vvp tb_asrc_top_chk.v asrc_top.v asrc_hb3.v asrc_hb3_wrap.v asrc_lag.v asrc_coef_1.v asrc_coef_2.v asrc_coef_3.v asrc_coef_4.v asrc_lag_coef.v
  vvp -n top$o.vvp | grep -E "asrc_top|RESULT"
done
iverilog -g2012 -o lat.vvp tb_asrc_lag_lat.v asrc_lag.v asrc_lag_coef.v && vvp -n lat.vvp | grep latency
