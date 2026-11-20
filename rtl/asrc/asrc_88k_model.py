# -*- coding: utf-8 -*-
"""STATUS (20.11.2026): WIP — NOT a golden. Do not use for bit-exact comparison.

Confirmed by measurement (chk_88k.py, chk_stream88.py):
  * the output halfband is fine on a clean stream: SINAD 150.8 dB (gen_hb191.py agrees);
  * the servo phases are bit-identical to the validated asrc_tick_model: 0 of 1140
    (n, mu) mismatches, 0 window rejects;
  * the second window sits 8..9 dense samples after the first, as designed.

Open: the composed output still measures 30..44 dB, and window 1 ALONE (which is the
validated tick-model output) measures the same, so the suspicion is now the *measurement*,
not the composition: a fixed-frequency sine fit on a short record under a ppm offset leaks
badly, and the peak-estimating fit made it worse (30 dB). Next step is therefore a plain
spectrum dump (top peaks of one output record, plus the same for asrc_tick_model.run on the
same stimulus) instead of another SINAD variant, and a bitwise comparison of the model's
window-1 samples against TM.run's y values (only (n, mu) has been compared so far).
"""
"""Bit-exact model of the adopted path (SPEC_ASRC_V2.md §10-11):

    v1 cascade x16 -> ring -> Lagrange twice per 44.1 kHz tick (88.2 kHz stream)
    -> output halfband 191 taps (48 folded MACs + centre) -> 44.1 kHz

Two windows per tick: the current phase and phase + R/2 (R = dense samples per tick,
2^-40 units), so the step between consecutive 88.2 kHz samples is uniform R/2. The servo
itself is untouched (still one tick() per 44.1 kHz tick, same KP/KI/LOCK_N/GEAR_N).

Produces the golden files used by the RTL testbench and prints SINAD / legality stats.

Run:  python asrc_88k_model.py            # 48k +100 ppm and 44.1k -250 ppm
      python asrc_88k_model.py 96000 0    # any rate/ppm
"""
import os
import re
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import asrc_model as M          # noqa: E402
import asrc_tick_model as TM    # noqa: E402

MOD = TM.MOD
TICK = TM.TICK
L_HB = 191
QHB = 27


def load_hb(path=os.path.join(HERE, 'hb191_coef.v')):
    txt = open(path, encoding='utf-8').read()
    c = {}
    for m in re.finditer(r"6'd(\d+): c = (-?)27'sd(\d+);", txt):
        c[int(m.group(1))] = int(m.group(3)) * (-1 if m.group(2) else 1)
    return [c.get(k, 0) for k in range(48)]


HB = load_hb()


def halfband(s, i):
    """44.1 kHz output at 88.2 kHz stream index i (= 2 * tick). Returns None if the
    window is not fully valid."""
    lo = i - (L_HB - 1)
    if lo < 0 or i >= len(s):
        return None
    acc = 0
    for k in range(48):
        a = s[i - 2 * k]
        b = s[i - (190 - 2 * k)]
        if a is None or b is None:
            return None
        acc += HB[k] * (a + b)
    c = s[i - 95]
    if c is None:
        return None
    acc += (1 << (QHB - 1)) * c                 # centre 0.5
    return (acc + (1 << (QHB - 1))) >> QHB


def run88(F, L, R, T0, n_ticks, servo):
    coefs = [M.load_coef(os.path.join(HERE, 'asrc_coef_%d.v' % s)) for s in (1, 2, 3, 4)]
    dL = M.hb_cascade(L, coefs)
    dR = M.hb_cascade(R, coefs)
    fq = M.lagrange_fixed()
    sL, sR = [], []
    trace = []
    fi = 0
    bad = 0
    for i in range(n_ticks):
        T = T0 + i * TICK
        while fi < len(F) and F[fi] < T:
            servo.frame(F[fi])
            fi += 1
        w = servo.tick(T)
        if w is None:
            sL += [None, None]
            sR += [None, None]
            continue
        n1, mu1 = w
        na1 = servo.n_abs
        Rr = servo.R
        ph2 = ((servo.phi - Rr) + (Rr >> 1)) % MOD
        na2 = (servo.phi_abs - Rr + (Rr >> 1)) >> 40
        mu2 = (ph2 >> 16) & 0xFFFFFF
        ok1 = (na1 - 2 >= 0) and (na1 + 3 < len(dL))
        ok2 = (na2 - 2 >= 0) and (na2 + 3 < len(dR))
        if not (ok1 and ok2):
            bad += 1
            sL += [None, None]
            sR += [None, None]
            continue
        sL.append(M.lagrange(dL[na1 - 2:na1 + 4], mu1, fq))
        sL.append(M.lagrange(dL[na2 - 2:na2 + 4], mu2, fq))
        sR.append(M.lagrange(dR[na1 - 2:na1 + 4], mu1, fq))
        sR.append(M.lagrange(dR[na2 - 2:na2 + 4], mu2, fq))
        trace.append((i, n1, mu1, na2 & 0xFFFF, mu2, servo.e, Rr, int(servo.locked)))
    out = []
    for i in range(n_ticks):
        out.append((i, halfband(sL, 2 * i), halfband(sR, 2 * i)))
    return out, trace, bad, sL, sR


def sinad(y, f, fs=44100.0):
    """SINAD with a frequency estimate: the servo pulls the output tone by the ppm offset,
    so fitting at the nominal frequency leaks (-40 dB on a 55 ms record) and looks like a
    broken model. Estimate the peak first, then fit at that frequency."""
    y = np.asarray(y, dtype=float)
    n = len(y)
    w = np.blackman(n)
    S = np.abs(np.fft.rfft(y * w))
    fr = np.fft.rfftfreq(n, 1.0 / fs)
    k = int(np.argmin(np.abs(fr - f)))
    lo, hi = max(1, k - 3), min(len(S) - 1, k + 3)
    k = lo + int(np.argmax(S[lo:hi + 1]))
    if 0 < k < len(S) - 1:                      # parabolic peak
        a, b, c = S[k - 1], S[k], S[k + 1]
        d = 0.5 * (a - c) / (a - 2 * b + c) if (a - 2 * b + c) != 0 else 0.0
        fest = fr[k] + d * (fr[1] - fr[0])
    else:
        fest = fr[k]
    t = np.arange(n) / fs
    A = np.column_stack([np.sin(2 * np.pi * fest * t), np.cos(2 * np.pi * fest * t),
                         np.ones_like(t)])
    coef, *_ = np.linalg.lstsq(A, y, rcond=None)
    r = y - A @ coef
    return 10 * np.log10(np.sum((A[:, :2] @ coef[:2]) ** 2) / np.sum(r ** 2))


def run_case(fs_in=48000.0, ppm=100.0, n_ticks=3000, dir_out=None,
             LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6, verbose=True):
    n_frames = int(n_ticks * TICK / (112.896e6 / fs_in)) + 400
    F, L, R = TM.make_stimulus(fs_in, ppm, n_frames)
    sv = TM.Servo(LOCK_N=LOCK_N, GEAR_N=GEAR_N, ACQ_LOG2=ACQ_LOG2)
    out, tr, bad, sL, sR = run88(F, L, R, 500, n_ticks, sv)
    ok = [o for o in out if o[1] is not None]
    if verbose:
        print('fs_in=%.0f ppm=%+.0f: valid outputs %d/%d, window rejects %d, locked=%d'
              % (fs_in, ppm, len(ok), n_ticks, bad, tr[-1][7] if tr else 0))
    res = {}
    if len(ok) > 500:
        yl = [o[1] for o in ok][-1500:]
        yr = [o[2] for o in ok][-1500:]
        res['sinad_l'] = sinad(yl, 997.0)
        res['sinad_r'] = sinad(yr, 7000.0)
        if verbose:
            print('  SINAD L(997 Hz) %.1f dB, R(7 kHz) %.1f dB' % (res['sinad_l'], res['sinad_r']))
    if dir_out:
        os.makedirs(dir_out, exist_ok=True)
        with open(os.path.join(dir_out, 'frames.txt'), 'w') as f:
            for a, b, c in zip(F, L, R):
                f.write('%d %d %d\n' % (a, b, c))
        with open(os.path.join(dir_out, 'out.txt'), 'w') as f:
            f.write('# tick yl yr  fs_in=%.1f ppm=%+.1f LOCK_N=%d GEAR_N=%d ACQ_LOG2=%d\n'
                    % (fs_in, ppm, LOCK_N, GEAR_N, ACQ_LOG2))
            for (i, yl, yr) in out:
                if yl is not None:
                    f.write('%d %d %d\n' % (i, yl, yr))
        with open(os.path.join(dir_out, 'trace.txt'), 'w') as f:
            f.write('# tick n1 mu1 n2 mu2 e R locked\n')
            for row in tr:
                f.write(' '.join(str(v) for v in row) + '\n')
        if verbose:
            print('  golden ->', dir_out)
    return res


if __name__ == '__main__':
    if len(sys.argv) >= 3:
        run_case(float(sys.argv[1]), float(sys.argv[2]))
    else:
        run_case(48000.0, 100.0, dir_out=os.path.join(HERE, 'golden_88k_48p100'))
        run_case(44100.0, -250.0, dir_out=os.path.join(HERE, 'golden_88k_44m250'))
