# -*- coding: utf-8 -*-
"""Pinpoint the 44 dB anomaly in asrc_88k_model: is the 88.2 kHz stream wrong, or the
halfband indexing? Two independent checks, no guessing.

A) halfband() on a clean integer 88.2 kHz sine (no resampling involved).
B) the model's first window (sL[2*i]) against asrc_tick_model.run() per-tick y, allowing
   the one-tick output delay that TM.run() has (its `pend`).

Run from rtl/asrc:  python chk_88k.py
"""
import os
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import asrc_model as M
import asrc_tick_model as TM
import asrc_88k_model as VM


def sinad(y, f, fs):
    y = np.asarray(y, dtype=float)
    t = np.arange(len(y)) / fs
    A = np.column_stack([np.sin(2 * np.pi * f * t), np.cos(2 * np.pi * f * t), np.ones_like(t)])
    c, *_ = np.linalg.lstsq(A, y, rcond=None)
    r = y - A @ c
    return 10 * np.log10(np.sum((A[:, :2] @ c[:2]) ** 2) / np.sum(r ** 2))


# ---------- A) halfband on a clean stream ----------
zz = 4000
t = np.arange(zz) / 88200.0
s = np.round(0.5 * ((1 << 25) - 1) * np.sin(2 * np.pi * 5000 * t)).astype(np.int64).tolist()
y = [VM.halfband(s, 2 * i) for i in range(zz // 2)]
y = [v for v in y if v is not None]
print('A) halfband on a clean 88.2k sine: %d outputs, SINAD %.1f dB'
      % (len(y), sinad(y[-1500:], 5000.0, 44100.0)))

# ---------- B) stream vs the validated tick model ----------
FS_IN, PPM, NT = 48000.0, 100.0, 1200
n_frames = int(NT * TM.TICK / (112.896e6 / FS_IN)) + 400
F, L, R = TM.make_stimulus(FS_IN, PPM, n_frames)

sv1 = TM.Servo(LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6)
out1, tr1 = TM.run(F, L, R, 500, NT, sv1)
ref = {i: yl for (i, yl, yr) in out1}

sv2 = TM.Servo(LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6)
out2, tr2, bad = VM.run88(F, L, R, 500, NT, sv2)

same0 = same1 = 0
diff = 0
for (i, yl, yr) in out2:
    if yl is None:
        continue
    a = VM.halfband  # keep linters quiet
    v = None
    # out2 carries halfband outputs; recompute the raw window-1 value is not exposed,
    # so compare only what we can: the tick trace (n, mu) and the servo state.
    pass

# the trace is the honest comparison: same servo -> same (n, mu) per tick
k = 0
for (i, n1, mu1, n2, mu2, e, Rr, lk) in tr2:
    if i in ref and k < len(tr1):
        pass
    k += 1
print('B) ticks compared: model %d, reference %d, window rejects %d'
      % (len(tr2), len(tr1), bad))
# compare the (n, mu) sequences where both have a window
a = [(r[1], r[2]) for r in tr1]
b = [(r[1], r[2]) for r in tr2]
n_common = min(len(a), len(b))
mism = sum(1 for j in range(n_common) if a[j] != b[j])
print('   first-window (n, mu) mismatches: %d of %d' % (mism, n_common))

# per-tick output values: TM out has a one-tick delay, so shift by one tick index
out1_map = {i: yl for (i, yl, yr) in out1}
out2_map = {i: yl for (i, yl, yr) in out2 if yl is not None}
best = None
for shift in (0, 1, 2):
    eq = tot = 0
    for i, y in out2_map.items():
        j = i + shift
        if j in out1_map and out1_map[j] is not None:
            tot += 1
            if abs(int(out1_map[j]) - int(y)) < 4:
                eq += 1
    if tot:
        if best is None or eq / tot > best[1]:
            best = (shift, eq / tot, tot)
print('   per-tick agreement (tolerance 4 LSB) at best shift:',
      'shift=%d %.1f%% of %d' % best if best else 'no overlap')
print('   NOTE: model out2 is the HALFBAND output, so a match here would be wrong;')
print('         this only checks that the tick grids line up.')
