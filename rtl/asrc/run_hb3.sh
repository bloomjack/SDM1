#!/bin/sh
# Run in the package-9 directory (plus asrc_lag.v, asrc_lag_coef.v, asrc_coef_4.v, golden/resample_* from package 8).
for s in 1 2 3; do for bp in "" "-DBP"; do
  iverilog -g2012 $bp -DST=$s -DGIN="\"golden/hb${s}_in.txt\"" -DGOUT="\"golden/hb${s}_out.txt\"" -o h$s.vvp tb_asrc_hb_bp.v asrc_hb3.v asrc_hb3_wrap.v asrc_coef_$s.v
  echo -n "ST$s ${bp:-noBP}: "; vvp -n h$s.vvp | grep asrc_hb
done; done
for o in 0 4294966296; do
  iverilog -g2012 -DOFS=$o -o top$o.vvp tb_asrc_top_chk.v asrc_top.v asrc_hb3.v asrc_hb3_wrap.v asrc_lag.v asrc_coef_1.v asrc_coef_2.v asrc_coef_3.v asrc_coef_4.v asrc_lag_coef.v
  vvp -n top$o.vvp | grep -E "asrc_top|RESULT"
done
