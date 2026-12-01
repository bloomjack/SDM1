# -*- coding: utf-8 -*-
"""T32 — AA system path: the real asrc_feeder (AA=1) + HB255 against the tick model.

The gap this closes: P2 (HB255 engine), P3 (second window in the core) and T29/T31 were
checked block by block, but the P4 *integration* (4-cycle feed order, HB trigger, L/R
pairing, presentation tick, dac_top latch) was only built, never simulated. It is also the
first test that fails when the pair-capture pulse phase is wrong (out_valid is a 1-clk pulse
one clock after the tick).

RTL:   tb_aa_sys.v drives I2S (BCK = clk/40, 44.1 kHz frames), logs the rx frame times the
       servo actually sees, the latched asrc_l_r/asrc_r_r pairs, and (with -DFULL) the dt_chain
       k codes.
Model: asrc_tick_model.Servo (bit-exact servo) fed with the SAME frame times, x16 cascade,
       two Lagrange windows, the HB255 ROM/rounding, odd anchor (the HB job fires on the 2nd
       sample of each pair), and dt_model_st.chain for the k codes.

The expected presentation latency is not hard-coded: the model scans the constant shift and
requires exactly one shift with zero mismatches over the whole compared range.

Run:  python chk_aa_sys.py            # fast: AA seam (+ latch), ~1 min simulation
      python chk_aa_sys.py --full     # also compares the 128*fs k stream (MBD golden)
"""
import os
import re
import subprocess
import sys

RTL = os.path.dirname(os.path.abspath(__file__))
ASRC = os.path.join(RTL, 'asrc')
sys.path.insert(0, ASRC)

import numpy as np                     # noqa: E402
import asrc_model as M                 # noqa: E402
import asrc_tick_model as TM           # noqa: E402

IVERILOG = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else __import__('shutil').which('iverilog')
VVP = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else __import__('shutil').which('vvp')

MOD = TM.MOD
TICK = TM.TICK
FS = 44100.0
FS_CLK = 112.896e6

# keep in sync with tb_aa_sys.v parameters
NT, ACQ, LOCK_N, GEAR_N = 1400, 6, 400, 1500
GAIN = 105513                          # fade_muten GAIN_NOM (0.805, Q1.17)
NCOEF = 64                             # HB255 folded MACs

SRC = ['tb_aa_sys.v',
       'asrc/asrc_feeder.v', 'asrc/asrc_hb255.v', 'asrc/hb255_coef.v',
       'asrc/asrc_rx_i2s.v', 'asrc/asrc_dec2.v', 'asrc/dec2_coef.v',
       'asrc/asrc_servo.v', 'asrc/asrc_core_t.v', 'asrc/asrc_hb3s.v',
       'asrc/asrc_coef_1.v', 'asrc/asrc_coef_2.v', 'asrc/asrc_coef_3.v',
       'asrc/asrc_coef_4.v', 'asrc/asrc_lag.v', 'asrc/asrc_lag_coef.v']
SRC_FULL = ['dt_chain.v', 'hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v', 'sdm_core.v']


# ---------------------------------------------------------------- stimulus
def gen_stim(path, n, f_l=997.0, f_r=7000.0, amp=0.5):
    k = np.arange(n)
    L = np.round(amp * 8388607.0 * np.sin(2 * np.pi * f_l * k / FS)).astype(np.int64)
    R = np.round(amp * 8388607.0 * np.sin(2 * np.pi * f_r * k / FS + 0.3)).astype(np.int64)
    with open(path, 'w', encoding='ascii', newline='\n') as f:
        f.write('\n'.join('%d %d' % (a, b) for a, b in zip(L, R)) + '\n')


# ---------------------------------------------------------------- HB255
def load_hb255(path=None):
    path = path or os.path.join(ASRC, 'hb255_coef.v')
    txt = open(path, encoding='utf-8').read()
    d = {}
    for m in re.finditer(r"6'd(\d+): c = (-?)27'sd(\d+);", txt):
        d[int(m.group(1))] = int(m.group(3)) * (-1 if m.group(2) else 1)
    return [d.get(i, 0) for i in range(NCOEF)]


HB = load_hb255()


def hb255(s, i):
    """One 44.1 kHz output, exactly asrc_hb255.v computes it, anchored at stream index i.
    The RTL job is queued on the 2nd sample of a pair, so the anchor is odd; unwritten
    ring addresses (i < 0) read 0 because the engine zeroes all 512 words after reset."""
    acc = 0
    for k in range(NCOEF):
        a = s[i - 2 * k] if i - 2 * k >= 0 else 0
        b = s[i - 254 + 2 * k] if i - 254 + 2 * k >= 0 else 0
        acc += HB[k] * (a + b)
    xc = s[i - 127] if i - 127 >= 0 else 0
    y = (acc + (xc << 26) + (1 << 26)) >> 27
    return max(-(1 << 25), min((1 << 25) - 1, y))


# ---------------------------------------------------------------- model
def six(d, i):
    return [d[i + k] if 0 <= i + k < len(d) else 0 for k in range(6)]


def legal(W, n):
    return ((W - n - 4) & 0xFFFF) < 0x8000


def run_model(frames, ticks, rx):
    """frames: the cycles the servo sees (F only is used); rx: the (ch, 26-bit sample)
    stream the receiver actually hands to the cascade. Taking the samples from the rx log
    (not from the stimulus file) removes the transport start-up phase from the comparison:
    a capture that begins mid-frame legitimately starts the two channels one slot apart."""
    F = [f[0] for f in frames]
    L26 = [s[1] for s in rx if s[0] == 0]
    R26 = [s[1] for s in rx if s[0] == 1]
    coefs = [M.load_coef(os.path.join(ASRC, 'asrc_coef_%d.v' % s)) for s in (1, 2, 3, 4)]
    dL = M.hb_cascade(L26, coefs)
    dR = M.hb_cascade(R26, coefs)
    fq = M.lagrange_fixed()
    sv = TM.Servo(LOCK_N=LOCK_N, GEAR_N=GEAR_N, ACQ_LOG2=ACQ)
    sL, sR = [], []
    trace, zeros = [], 0
    fi = 0
    for (T, tk, sok, al, ar) in ticks:
        while fi < len(F) and F[fi] < T:
            sv.frame(F[fi])
            fi += 1
        W = 16 * fi                                  # cascade outputs per channel so far
        w = sv.tick(T)
        if w is None:
            continue
        n1, mu1 = w
        na1 = sv.n_abs
        Rr = sv.R
        ph2 = ((sv.phi - Rr) + (Rr >> 1)) % MOD      # phi before this tick's update + R/2
        na2 = (sv.phi_abs - Rr + (Rr >> 1)) >> 40
        mu2 = (ph2 >> 16) & 0xFFFFFF
        n2 = na2 & 0xFFFF
        if legal(W, n1 & 0xFFFF) and legal(W, n2):
            yl1 = M.lagrange(six(dL, na1 - 2), mu1, fq)
            yr1 = M.lagrange(six(dR, na1 - 2), mu1, fq)
            yl2 = M.lagrange(six(dL, na2 - 2), mu2, fq)
            yr2 = M.lagrange(six(dR, na2 - 2), mu2, fq)
        else:
            yl1 = yr1 = yl2 = yr2 = 0
            zeros += 1
        sL += [yl1, yl2]
        sR += [yr1, yr2]
        trace.append((tk, n1, mu1, n2, mu2, sv.e, Rr, int(sv.locked)))
    aa = []
    for m in range(len(sL) // 2):
        aa.append((hb255(sL, 2 * m + 1), hb255(sR, 2 * m + 1)))
    return aa, trace, zeros, sL, sR


# ---------------------------------------------------------------- io
def rd(path):
    out = []
    with open(path, encoding='ascii') as f:
        for line in f:
            if not line.strip():
                continue
            out.append([int(x) for x in line.split()])
    return out


def build_run(full):
    out = 't_aa_full.vvp' if full else 't_aa.vvp'
    args = [IVERILOG, '-g2005'] + (['-DFULL'] if full else []) + ['-o', out] + SRC + (SRC_FULL if full else [])
    p = subprocess.run(args, cwd=RTL, capture_output=True, text=True)
    if p.returncode != 0:
        print('BUILD FAILED\n' + (p.stdout or '') + (p.stderr or ''))
        return None
    p = subprocess.run([VVP, out], cwd=RTL, capture_output=True, text=True)
    log = (p.stdout or '') + (p.stderr or '')
    print([l for l in log.splitlines() if l.startswith('RESULT')][-2:])
    if 'RESULT: DONE' not in log:
        print('SIM FAILED\n' + log[-2000:])
        return None
    return log


def main():
    full = '--full' in sys.argv
    gen_stim(os.path.join(RTL, 'aa_sys_in.txt'), NT + 600)
    if build_run(full) is None:
        return 1

    frames = rd(os.path.join(RTL, 'aa_sys_frames.txt'))
    ticks = rd(os.path.join(RTL, 'aa_sys_ticks.txt'))
    rx = rd(os.path.join(RTL, 'aa_sys_rx.txt'))
    aa, tr, zeros, _, _ = run_model(frames, ticks, rx)

    first_sok = next(tk for (T, tk, sok, a, b) in ticks if sok)
    print('  frames %d, ticks %d, windows %d, illegal windows %d, lock at tick %s, stream_ok at %d'
          % (len(frames), len(ticks), len(aa), zeros,
             next((t[0] for t in tr if t[7]), '-'), first_sok))

    # ---- AA seam: scan the constant presentation shift ----
    # window ordinal -> tick (the model's first window is not tick 0: acquisition)
    ordinal = {t[0]: m for m, t in enumerate(tr)}
    res = []
    for d in range(0, 9):
        bad = n = 0
        for (T, tk, sok, al, ar) in ticks:
            # the bench logs al/ar PRE-edge, i.e. the pair latched at the previous tick:
            # the first latch written after stream_ok rises is still the pre-ok value.
            if not sok or tk <= first_sok + 1:
                continue
            m = ordinal.get(tk - d)
            if m is None or m < 0 or m >= len(aa):
                continue
            n += 1
            if (aa[m][0] >> 2) != al or (aa[m][1] >> 2) != ar:
                bad += 1
        res.append((bad, n, d))
    good = [r for r in res if r[0] == 0 and r[1] > 100]
    print('  shift scan (d: mismatches/samples): ' + ' '.join('%d:%d/%d' % (d, b, n) for b, n, d in res))
    if len(good) != 1:
        print('RESULT: FAIL (no unique bit-exact presentation shift)')
        return 1
    d = good[0][2]
    print('  AA latch == model at shift %d over %d samples' % (d, good[0][1]))

    # ---- k stream (MBD golden): needs the FULL build ----
    if full:
        kl_path = os.path.join(RTL, 'aa_sys_kl.txt')
        kr_path = os.path.join(RTL, 'aa_sys_kr.txt')
        import dt_model_st as D
        seq_l, seq_r = [], []
        for (T, tk, sok, al, ar) in ticks:
            m = ordinal.get(tk - d, -1)
            if sok and 0 <= m < len(aa):
                seq_l.append(aa[m][0] >> 2)
                seq_r.append(aa[m][1] >> 2)
            else:
                seq_l.append(0)
                seq_r.append(0)
        kl = D.chain(seq_l, gain=GAIN)
        kr = D.chain(seq_r, gain=GAIN)
        kl_rtl = [int(x[0]) for x in rd(kl_path)] if os.path.exists(kl_path) else []
        kr_rtl = [int(x[0]) for x in rd(kr_path)] if os.path.exists(kr_path) else []
        n = min(len(kl), len(kl_rtl), len(kr), len(kr_rtl))
        bl = sum(1 for i in range(n) if kl[i] != kl_rtl[i])
        br = sum(1 for i in range(n) if kr[i] != kr_rtl[i])
        print('  k stream: model %d/%d, RTL %d/%d, compared %d, mismatches L %d R %d'
              % (len(kl), len(kr), len(kl_rtl), len(kr_rtl), n, bl, br))
        if n < 1000 or bl or br:
            print('RESULT: FAIL (k stream)')
            return 1

    print('RESULT: PASS')
    return 0


if __name__ == '__main__':
    sys.exit(main())
