# -*- coding: utf-8 -*-
"""asrc_88k_model checks (verifier rewrite, 20.11.2026).
A) halfband() on a clean integer 88.2 kHz sine.
B) window 1 of the 88.2k model == asrc_tick_model.run() output, BIT FOR BIT (TM presents
   the window of tick i at tick i+1), and window 2 offset.
C) SINAD of the composed 44.1 kHz output at the EXACT tone frequency (short tb params:
   expect ~94 dB, the loop is not settled; HW params, see hw_check: 145-146 dB)."""
import os, sys
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import asrc_tick_model as TM
import asrc_88k_model as VM

t = np.arange(4000) / 88200.0
s = np.round(0.5 * ((1 << 25) - 1) * np.sin(2 * np.pi * 5000 * t)).astype(np.int64).tolist()
y = [v for v in (VM.halfband(s, 2 * i) for i in range(2000)) if v is not None]
print('A) halfband on a clean 88.2k sine: %d outputs, SINAD %.1f dB' % (len(y), VM.sinad(y[-1500:], 5000.0)))

FS_IN, PPM, NT = 48000.0, 100.0, 3000
F, L, R = TM.make_stimulus(FS_IN, PPM, int(NT * TM.TICK / (112.896e6 / FS_IN)) + 400)
o1, t1 = TM.run(F, L, R, 500, NT, TM.Servo(LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6))
out, tr, bad, sL, sR = VM.run88(F, L, R, 500, NT, TM.Servo(LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6))
refL = {i: a for (i, a, b) in o1 if a is not None}; refR = {i: b for (i, a, b) in o1 if b is not None}
nd = nc = 0
for i in range(NT):
    if sL[2 * i] is not None and (i + 1) in refL:
        nc += 1; nd += (sL[2 * i] != refL[i + 1]) + (sR[2 * i] != refR[i + 1])
d = [r[3] - r[1] for r in tr]
print('B) window 1 vs TM.run (L and R): %d ticks compared, %d differ; window rejects %d; '
      'window2-window1 = %d..%d dense' % (nc, nd, bad, min(d), max(d)))
k = 1 + PPM * 1e-6
yl = [o[1] for o in out if o[1] is not None][-1500:]; yr = [o[2] for o in out if o[2] is not None][-1500:]
print('C) 44.1k output (short params): L %.1f dB, R %.1f dB at the exact frequency'
      % (VM.sinad(yl, 997.0 * k), VM.sinad(yr, 7000.0 * k)))
print('RESULT: %s' % ('PASS' if nd == 0 and bad == 0 and nc > 2000 else 'FAIL'))
