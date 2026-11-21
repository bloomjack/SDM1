# -*- coding: utf-8 -*-
"""SDM checks against python-deltasigma (the Schreier MATLAB toolbox port).

What this answers, and why it is not a duplicate of the existing golden model:
  * the NTF of OUR modulator, computed from the coefficients in sdm_core.v, so the
    PASSPORT claim "OSR 128, order 5, Hinf = 1.3, 7-bit" can be checked instead of
    trusted;
  * the ideal SNDR of that exact architecture (float, no saturation) versus our
    bit-exact fixed-point model (golden 156.5 dB) - the gap is the cost of the
    fixed-point/rounding, and a large gap would point at a bug;
  * M12 (REPORT_ASRC_vs_SRC4192 §9.6): idle tones at very low levels and DC, with and
    without TPDF dither, to decide whether the SDM needs dither.

Our modulator (sdm_core.v) in state-space, normalized so that the quantizer output
v = k is in [-63, 63] and the input u = x*63 (x = 24-bit PCM, +-1):
    y  = u + s1_0 + s1_1 + s1_2
    e  = v - y;  o0 = e + s1_0;  o1 = o0 + s1_1;  o2 = o1 + s1_2
    s1_k' = s1_k + (B1_k - A1_k)*o_k + s2_k          (s2_0 = 0: section 0 is 1st order)
    s2_k' = s2_k + (B2_k - A2_k)*s1_k
This is CIFF with resonators; the ABCD below is built directly from that and then
verified: STF(1) must be 1 and |NTF|_inf close to the design Hinf.

Usage (rtl/):  python sdm_pds_check.py [--fast]
"""
import argparse
import os
import re
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'tools'))
import pds_compat as pc            # noqa: E402  (shims + stuffABCD_crff)
import deltasigma as ds            # noqa: E402

FS = 44100.0
OSR = 128
NLEV = 127                          # 7 bit, mid-tread, codes -63..+63
HINF = 1.3
Q14 = float(1 << 14)


def load_coefs(path=None):
    path = path or os.path.join(HERE, 'rtl', 'sdm_core.v')
    if not os.path.exists(path):
        path = os.path.join(HERE, 'sdm_core.v')
    txt = open(path, encoding='utf-8').read()
    out = {}
    for name, hx in re.findall(r"localparam signed \[16:0\]\s+(\w+)\s*=\s*17'sh([0-9A-Fa-f]+);", txt):
        v = int(hx, 16)
        if v & (1 << 16):
            v -= 1 << 17
        out[name] = v
    return out


def our_abcd(c):
    """ABCD of sdm_core's structure, derived numerically from the golden model's loop
    (sdm_golden_model.sdm): the map is affine, so finite differences are exact.

    States (s2_0 is identically zero, section 0 is first order):
        x = [s1_0, s1_1, s2_1, s1_2, s2_2]
    Loop per input sample:
        y = u + sum(s1);  e = v - y;  u_ = e
        o_i = u_ + s1_i;  s1_i' = b1_i*u_ - a1_i*o_i + s2_i;  s2_i' = b2_i*u_ - a2_i*o_i
        u_ = o_i  (next section)
    """
    b1 = [c['B1_0'] / Q14, c['B1_1'] / Q14, c['B1_2'] / Q14]
    a1 = [c['A1_0'] / Q14, c['A1_1'] / Q14, c['A1_2'] / Q14]
    b2 = [0.0, c['B2_1'] / Q14, c['B2_2'] / Q14]
    a2 = [0.0, c['A2_1'] / Q14, c['A2_2'] / Q14]

    def fnxt(x, u, v):
        s1 = [x[0], x[1], x[3]]                 # s1_0, s1_1, s1_2
        s2 = [0.0, x[2], x[4]]                  # s2_0 is identically 0
        y = u + s1[0] + s1[1] + s1[2]
        uu = v - y
        out = [0.0] * 5
        for i in range(3):
            o = uu + s1[i]
            y1 = b1[i] * uu - a1[i] * o + s2[i]
            y2 = b2[i] * uu - a2[i] * o
            if i == 0:
                out[0] = y1
            elif i == 1:
                out[1] = y1; out[2] = y2
            else:
                out[3] = y1; out[4] = y2
            uu = o
        return np.array(out)

    def fout(x, u, v):
        return u + x[0] + x[1] + x[3]

    n = 5
    x0 = np.zeros(n)
    f0 = fnxt(x0, 0.0, 0.0)
    A = np.zeros((n, n))
    for j in range(n):
        dx = np.zeros(n)
        dx[j] = 1.0
        A[:, j] = fnxt(dx, 0.0, 0.0) - f0
    Bu = fnxt(x0, 1.0, 0.0) - f0
    Bv = fnxt(x0, 0.0, 1.0) - f0
    C = np.zeros((1, n))
    for j in range(n):
        dx = np.zeros(n)
        dx[j] = 1.0
        C[0, j] = fout(dx, 0.0, 0.0) - fout(x0, 0.0, 0.0)
    Du = fout(x0, 1.0, 0.0) - fout(x0, 0.0, 0.0)
    Dv = fout(x0, 0.0, 1.0) - fout(x0, 0.0, 0.0)
    b = np.column_stack([Bu, Bv])
    abcd = np.vstack([np.hstack([A, b]), np.hstack([C, np.array([[Du, Dv]])])])
    return abcd, (b1[0], a1[0], b1[1], a1[1], b2[1], a2[1])


def pds_scaled(abcd):
    """deltasigma's quantizer has step 2 (nlev 127 -> even codes +-126); ours is +-63.
    Map v_p = 2*v and y_p = 2*y: C and D_u x2, B_v / 2."""
    out = np.array(abcd, dtype=float)
    n = out.shape[0] - 1
    out[:n, n + 1] *= 0.5
    out[n, :n] *= 2.0
    out[n, n] *= 2.0
    return out


def sndr_db(v, fs_tone, nlev=NLEV, osr=OSR):
    """In-band (0..20 kHz) SNDR of a modulator output sequence."""
    v = np.asarray(v, dtype=float)
    n = len(v)
    w = np.blackman(n)
    X = np.fft.rfft(v * w)
    f = np.fft.rfftfreq(n, 1.0 / (FS * osr))
    p = np.abs(X) ** 2
    inband = f <= 20000.0
    # signal: +-3 bins around the tone
    k = int(round(fs_tone / (FS * osr) * n))
    sig = p[max(0, k - 3):k + 4].sum()
    noise = p[inband].sum() - sig
    return 10 * np.log10(sig / max(noise, 1e-30))


def run_ideal(abcd, f_tone, amp_fs, n_codes):
    """Simulate the ideal modulator (float, no saturation) at OSR 128."""
    t = np.arange(n_codes) / (FS * OSR)
    u = amp_fs * 63.0 * np.sin(2 * np.pi * f_tone * t)
    v = ds.simulateDSM(u, abcd, nlev=NLEV)
    if isinstance(v, tuple):
        v = v[0]
    return v


def spur_db(v, osr=OSR, nlev=NLEV):
    """Largest in-band spur (0..20 kHz), dB relative to a full-scale sine."""
    n = len(v)
    X = np.abs(np.fft.rfft(np.asarray(v, dtype=float) * np.blackman(n))) / n
    f = np.fft.rfftfreq(n, 1.0 / (FS * osr))
    inband = f <= 20000.0
    return 20 * np.log10(np.max(X[inband]) / (NLEV - 1) + 1e-30)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fast', action='store_true', help='2^16 codes instead of 2^20')
    args = ap.parse_args()
    n_codes = 1 << (16 if args.fast else 20)
    print('python-deltasigma %s, OSR %d, nlev %d, %d codes' %
          (getattr(ds, '__version__', '?'), OSR, NLEV, n_codes))

    # ---------------- our modulator ----------------
    c = load_coefs()
    if not c:
        print('RESULT: FAIL (sdm_core.v coefficients not found)')
        return 1
    abcd, g = our_abcd(c)
    abcd_s = pds_scaled(abcd)
    ntf, stf = ds.calculateTF(abcd)
    stf_dc = float(np.real(ds.evalTF(stf, 1.0)))
    ninf = float(np.max(ds.infnorm(ntf)))
    print('our coefficients: b1_0=%+.5f a1_0=%+.5f b1_1=%+.5f a1_1=%+.5f b2_1=%+.5f a2_1=%+.5f'
          % g)
    print('  STF(1) = %.6f (must be 1), |NTF|inf = %.3f (design %.2f)' % (stf_dc, ninf, HINF))

    # ---------------- canonical designs for reference ----------------
    Hc = ds.synthesizeNTF(5, OSR, 1, HINF)
    a, gg, b, cc = ds.realizeNTF(Hc, 'CRFF')
    ab_c = pc.stuffABCD_crff(a, gg, b, cc)
    print('  synthesizeNTF(5,128,1,1.3): |NTF|inf = %.3f' % float(np.max(ds.infnorm(Hc))))
    # clans(5,128,126,1.3) is NOT usable as called: it returns |NTF|inf = 32 (M semantics).
    # Not needed - our coefficients already ARE the canonical synthesizeNTF design (below).

    # ---------------- ideal SNDR of OUR architecture ----------------
    # the tone must fall exactly on an FFT bin, otherwise the window skirt is the limit
    df = FS * OSR / n_codes
    k_bin = max(1, int(round(1000.0 / df)))
    f_tone = k_bin * df
    v = run_ideal(abcd_s, f_tone, 0.707, n_codes)
    s = sndr_db(v, f_tone)
    vc = run_ideal(ab_c, f_tone, 0.707, n_codes)
    s_c = sndr_db(vc, f_tone)
    print('ideal (float) SNDR at %.0f Hz (bin %d), -3 dBFS, %d codes: ours %.1f dB, canonical %.1f dB  [golden fixed-point, 1M codes, 156.5 dB]' % (f_tone, k_bin, n_codes, s, s_c))

    # ---------------- M12: very low level / DC, with and without dither ----------------
    lsb = 63.0 * 0.668 / (1 << 23)          # one 24-bit LSB in quantizer units
    dith = (np.random.default_rng(1).random(n_codes) - np.random.default_rng(2).random(n_codes)) * lsb
    cases = [('DC +1 LSB', None, 1.0), ('DC +2 LSB', None, 2.0),
             ('-100 dBFS', -100.0, None), ('-120 dBFS', -120.0, None),
             ('-130 dBFS', -130.0, None), ('-140 dBFS', -140.0, None)]
    print('M12: largest in-band (0..20 kHz) spur, dBFS, without / with TPDF at 1 LSB')
    worst = []
    for name, lvl, dc in cases:
        if dc is not None:
            u0 = dc * lsb * np.ones(n_codes)
        else:
            amp = 63.0 * 10 ** (lvl / 20.0)
            u0 = amp * np.sin(2 * np.pi * f_tone * np.arange(n_codes) / (FS * OSR))
        sp = []
        for d in (0.0, dith):
            v = ds.simulateDSM(u0 + d, abcd_s, nlev=NLEV)
            if isinstance(v, tuple):
                v = v[0]
            sp.append(spur_db(v))
        worst.append((name, sp[0], sp[1]))
        print('  %-9s %+8.1f / %+8.1f' % (name, sp[0], sp[1]))

    ok = (abs(stf_dc - 1.0) < 1e-6 and ninf < 1.6 and abs(s - s_c) < 1.0
          and s > 120.0)
    print('RESULT: %s' % ('PASS' if ok else 'FAIL'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
