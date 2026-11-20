# -*- coding: utf-8 -*-
"""SINAD of the 88.2 kHz stream itself (before the halfband). If this is bad, the second
window is wrong; if it is good, the composition of the two is wrong.

Run from rtl/asrc:  python chk_stream88.py
"""
import os
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import asrc_tick_model as TM
import asrc_88k_model as VM


def sinad(y, f, fs):
    y = np.asarray(y, dtype=float)
    t = np.arange(len(y)) / fs
    A = np.column_stack([np.sin(2 * np.pi * f * t), np.cos(2 * np.pi * f * t), np.ones_like(t)])
    c, *_ = np.linalg.lstsq(A, y, rcond=None)
    r = y - A @ c
    return 10 * np.log10(np.sum((A[:, :2] @ c[:2]) ** 2) / np.sum(r ** 2))


FS_IN, PPM, NT = 48000.0, 100.0, 2500
n_frames = int(NT * TM.TICK / (112.896e6 / FS_IN)) + 400
F, L, R = TM.make_stimulus(FS_IN, PPM, n_frames)
sv = TM.Servo(LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6)
out, tr, bad, sL, sR = VM.run88(F, L, R, 500, NT, sv)

# drop the acquisition part: keep the last 3000 valid pairs (6000 samples)
idx = [i for i, v in enumerate(sL) if v is not None]
tail = idx[-6000:]
y = [int(sL[i]) for i in tail]
fx = 997.0 * (1 + PPM * 1e-6)          # exact output tone frequency (verifier fix)
print('stream samples: %d, SINAD L(997 Hz) at 88.2 kHz: %.1f dB' % (len(y), sinad(y, fx, 88200.0)))

# even/odd halves separately: they come from the two different windows
ev = [int(sL[i]) for i in tail if i % 2 == 0]
od = [int(sL[i]) for i in tail if i % 2 == 1]
print('  even (window 1): %.1f dB   odd (window 2): %.1f dB'
      % (sinad(ev, fx, 44100.0), sinad(od, fx, 44100.0)))

# second-window phase check: (n2 - n1) must be ~8.7 dense samples per tick
d = [r[3] - r[1] for r in tr]
print('window2 - window1 dense offset: min %d max %d (expect ~8..9)' % (min(d), max(d)))
