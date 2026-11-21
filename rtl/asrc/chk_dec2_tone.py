"""T19: asrc_dec2 on TONES (T12 checks DC only and could not see the rev B read-schedule bug).
In-band gain at 1/10/20 kHz (192k and 176.4k) must be 0 +-0.001 dB; alias of 60/80/90 kHz
(192k) must be <= -90 dB. rev B (read schedule one clock early) gave -1.02 dB @20k and ~-6 dB alias.
Usage: python chk_dec2_tone.py   (run in rtl/asrc)"""
import os, shutil, subprocess, sys, numpy as np
IV = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else shutil.which('iverilog')
VV = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else shutil.which('vvp')
HERE = os.path.dirname(os.path.abspath(__file__))
A = 0.5 * 33554431
def run(f, fs):
    out = os.path.join(HERE, 'd2t_%d_%d.txt' % (fs, f))
    exe = os.path.join(HERE, 'd2t.vvp')
    subprocess.run([IV, '-g2005', '-DF=%d.0' % f, '-DFS=%d.0' % fs, '-DP=%d' % (112896000 // fs),
                    '-DOUT="%s"' % out.replace('\\', '/'), '-o', exe, 'tb_dec2_tone.v', 'asrc_dec2.v'],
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
for f in (60000, 80000, 90000):
    a = fit(run(f, 192000), 96000 - f, 192000); p = a <= -90.0; ok &= p
    print('%s alias %5d -> %5d Hz @ 192000: %.1f dB' % ('ok ' if p else 'BAD', f, 96000 - f, a))
print('RESULT: %s' % ('PASS' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
