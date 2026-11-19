#!/bin/sh
# ASRC tick-mode + servo regression (verifier). Self-contained; run in this directory.
S="asrc_core_t.v asrc_servo.v asrc_hb3s.v asrc_lag.v asrc_lag_coef.v asrc_coef_1.v asrc_coef_2.v asrc_coef_3.v asrc_coef_4.v"
echo "== 1. golden (model)"; python3 asrc_tick_model.py golden_tick 48000 100 5200; python3 asrc_tick_model.py golden_tick_441 44100 -250 5200
echo "== 2. closed loop 48k +100 ppm (W/n wrap)"; iverilog -g2012 -o t48.vvp tb_asrc_tick.v $S && vvp -n t48.vvp | grep -E "tick test|RESULT"
echo "== 3. closed loop 44.1k -250 ppm"; sed 's#golden_tick/#golden_tick_441/#g' tb_asrc_tick.v > tb_t441.v
iverilog -g2012 -o t441.vvp tb_t441.v $S && vvp -n t441.vvp | grep -E "tick test|RESULT"
echo "== 4. stream gap -> timeout -> reacquire"; iverilog -g2012 -DGAP0=2000 -DGAPN=40 -DNTICK=4300 -o tg.vvp tb_asrc_tick.v $S && vvp -n tg.vvp | grep -E "gap test|RESULT"
echo "== 5. asrc_hb3s stereo full scale ST1-3, BP on/off"
for s in 1 2 3; do for bp in "" "-DBP"; do
  iverilog -g2012 $bp -DST=$s -DFL="\"gs_${s}_L_in.txt\"" -DFR="\"gs_${s}_R_in.txt\"" -DGL="\"gs_${s}_L_out.txt\"" -DGR="\"gs_${s}_R_out.txt\"" -o f$s.vvp tb_hb3s_full.v asrc_hb3s.v asrc_coef_$s.v
  echo -n "${bp:-noBP} "; vvp -n f$s.vvp | grep "hb3s ST"
done; done
echo "== 6. asrc_top_s A1 regression demo (expect FAIL: outputs stop after the W wrap)"
iverilog -g2012 -o tw.vvp tb_asrc_top_s.v top_s_wrap_demo.v asrc_hb3s.v asrc_lag.v asrc_lag_coef.v asrc_coef_1.v asrc_coef_2.v asrc_coef_3.v asrc_coef_4.v && vvp -n tw.vvp | grep -E "asrc_top_s|RESULT"
echo "== 7. (optional, ~40 s) model quality: python3 long_check.py"
