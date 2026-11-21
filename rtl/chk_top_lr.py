"""T20: dac_top glue (real feed handshake) -> dt_chain -> CIC32 x2 -> pcm_mon, two runs:
MODE 0 (L = R): stage-0 per channel exact, k-stream L == R at equal index, monitor L == R;
MODE 1 (R = -L): stage-0 per channel exact, monitor |L + R| <= 4 LSB;
MODE 2 (R = -L, gain changes every tick and between L and R): stage-0 uses the gain latched at
the handshake of each sample (fade through hb_stage SCALE=1).
Caught: H7 hb_stage SCALE=1 read in_data one clock after the handshake (L history = R sample).
Usage: python chk_top_lr.py   (run in rtl/)"""
import os, shutil, subprocess, sys
IV = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else shutil.which('iverilog')
VV = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else shutil.which('vvp')
RTL = os.path.dirname(os.path.abspath(__file__))
SRC = ['tb_top_lr.v', 'dt_chain.v', 'interp_cascade.v', 'hb_stage.v', 'interp_coeffs.v', 'sdm_core.v',
       'cic128.v', 'asrc/pcm_mon.v', 'asrc/hb_dec_coef.v']
ok = True
for mode, tol in ((0, 0), (1, 4), (2, 1 << 30)):   # MODE 2: monitor check off (gain differs L/R)
    exe = os.path.join(RTL, 't20_%d.vvp' % mode)
    subprocess.run([IV, '-g2005', '-DMODE=%d' % mode, '-DTOL=%d' % tol, '-DNCYC=1200000', '-o', exe] + SRC,
                   cwd=RTL, check=True)
    r = subprocess.run([VV, '-n', exe], cwd=RTL, capture_output=True, text=True)
    line = [l for l in r.stdout.splitlines() if l.startswith('MODE')]
    print(line[0] if line else r.stdout[-300:])
    ok &= 'RESULT: PASS' in r.stdout
print('RESULT: %s' % ('PASS' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
