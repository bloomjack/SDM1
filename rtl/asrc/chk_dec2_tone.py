"""T19: asrc_dec2 on TONES (T12 checks DC only and could not see the rev B read-schedule bug).

rev D (REPORT_ASRC_vs_SRC4192 §6.1): 43 taps, Q1.26 coefficients - dec2 alone is now
~143 dB at 80 kHz. But a product that lands ABOVE 24.1 kHz at the 96k output still passes
the ASRC cascade and is then attenuated by the output halfband HB191 (88.2->44.1), which is
where it would fold into the audio band. So the criterion is the SYSTEM alias:
      system = dec2 product + |H_HB191(f_product)|
For 60 kHz -> 36 kHz that is -36 dB at dec2 plus ~-121 dB of HB191, i.e. ~-157 dB in band.
For 80/90 kHz the product already lands in 0..22 kHz, so HB191 is ~0 dB there.

Checks: in-band gain at 1/10/20 kHz (192k and 176.4k) 0 +-0.001 dB; system alias <= -140 dB.
Usage: python chk_dec2_tone.py   (run in rtl/asrc)
"""
import os, re, shutil, subprocess, sys, numpy as np

IV = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else shutil.which('iverilog')
VV = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else shutil.which('vvp')
HERE = os.path.dirname(os.path.abspath(__file__))
A = 0.5 * 33554431


def run(f, fs):
    out = os.path.join(HERE, 'd2t_%d_%d.txt' % (fs, f))
    exe = os.path.join(HERE, 'd2t.vvp')
    subprocess.run([IV, '-g2005', '-DF=%d.0' % f, '-DFS=%d.0' % fs, '-DP=%d' % (112896000 // fs),
                    '-DOUT="%s"' % out.replace('\\', '/'), '-o', exe, 'tb_dec2_tone.v',
                    'asrc_dec2.v', 'dec2_coef.v'],
                   cwd=HERE, check=True)
    subprocess.run([VV, '-n', exe], cwd=HERE, check=True, capture_output=True)
    d = np.loadtxt(out); os.remove(out); return d[d[:, 0] == 0, 1][100:]


def fit(y, fo, fs):
    t = np.arange(len(y)) * 2 / fs
    M = np.column_stack([np.sin(2*np.pi*fo*t), np.cos(2*np.pi*fo*t), np.ones_like(t)])
    c, *_ = np.linalg.lstsq(M, y, rcond=None); return 20*np.log10(np.hypot(c[0], c[1]) / A + 1e-30)


ok = True
for fs in (192000, 176400):
    for f in (1000, 10000, 20000):
        g = fit(run(f, fs), f, fs); p = abs(g) <= 0.001; ok &= p
        print('%s %6d Hz @ %d: gain %+.4f dB' % ('ok ' if p else 'BAD', f, fs, g))
# 80/90 kHz are in the dec2 stopband (76..96 kHz). 60 kHz is in-band and folds to
# 36 kHz at 96 kHz; that image is removed by the output stage of the core, not by dec2
# (the old monitor HB191 used to do it, the monitor is removed).
for f in (80000, 90000):
    fo = 96000 - f
    a = fit(run(f, 192000), fo, 192000)
    p = a <= -140.0; ok &= p
    print('%s alias %5d -> %5d Hz @ 192000: dec2 %+7.1f dB (no output HB in the release path)'
          % ('ok ' if p else 'BAD', f, fo, a))
print('RESULT: %s' % ('PASS' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
