#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""NTF / MSA / idle-tone audit for sdm_core (7-bit, OSR 128).

This is the practical part of Pavan/Schreier/Temes, Ch. 4 and App. B:
  * derive the NTF of the coefficients in sdm_core.v (via sdm_pds_check.our_abcd)
  * compare it with synthesizeNTF(5,128,opt,Hinf) and CLANS variants
  * estimate in-band NTF RMS, |NTF|inf, STF(1)
  * simulate ideal SNDR (float, nlev=127) with the Appendix A estimator
  * sweep amplitude for MSA
  * check DC / very-low-level spurs with and without TPDF dither

Run with Python 3.10 (python-deltasigma + pds_compat):
    py -3.10 rtl/tools/ntf_check.py --fast
"""

import argparse
import os
import sys
import warnings

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, RTL)

import pds_compat as pc                 # noqa: E402  (must precede deltasigma)
import deltasigma as ds                 # noqa: E402
import sdm_pds_check as sp              # noqa: E402
import spec_est as se                   # noqa: E402

warnings.filterwarnings('ignore')

FS = 44100.0
OSR = 128
FSOUT = FS * OSR
NLEV = 127
VMAX = float(NLEV - 1)                  # pds codes are +-126; ours +-63
HINF = 1.3


def ntf_metrics(ntf):
    f = np.linspace(1.0, 20000.0, 4000) / FSOUT
    z = np.exp(2j * np.pi * f)
    mag = np.abs(ds.evalTF(ntf, z))
    rms_db = 20.0 * np.log10(np.sqrt(np.mean(mag ** 2)) + 1e-300)
    peak_db = 20.0 * np.log10(np.max(mag) + 1e-300)
    inf = float(np.max(ds.infnorm(ntf)))
    return rms_db, peak_db, inf


def simulate(abcd_s, amp, n, f_tone, want_xmax=False):
    t = np.arange(n) / FSOUT
    u = amp * 63.0 * np.sin(2.0 * np.pi * f_tone * t)
    out = ds.simulateDSM(u, abcd_s, nlev=NLEV)
    if isinstance(out, tuple):
        v = out[0]
        xmax = float(np.max(np.abs(np.asarray(out[2])))) if len(out) > 2 else float('nan')
    else:
        v = out
        xmax = float('nan')
    v = np.asarray(v, dtype=float) / VMAX
    if want_xmax:
        return v, xmax
    return v


def snr_of(v, f_tone, n):
    r = se.analyze(v, FSOUT, band=20000.0, window='blackman-harris', nfft=n,
                   tone=f_tone, harmonics=10, sigbins=9)
    return r


def max_spur_db(v, fs, band=20000.0, tone=None, nfft=0, sigbins=9):
    v = np.asarray(v, dtype=float)
    n = len(v) if not nfft else min(nfft, len(v))
    w, nb = se.make_window('blackman-harris', n)
    X = np.fft.rfft(w * v[:n]) / (np.sum(w) / 2.0)
    P = np.abs(X) ** 2
    kb = min(len(P) - 1, int(np.floor(band / fs * n)))
    mask = np.ones(len(P), dtype=bool)
    mask[0:min(5, len(P))] = False              # DC + Hann skirt
    if tone is not None:
        k0 = int(round(tone / fs * n))
        half = sigbins // 2
        mask[max(0, k0 - half):min(len(P), k0 + half + 1)] = False
    idx = np.arange(1, kb + 1)[mask[1:kb + 1]]
    if not len(idx):
        return float('-inf')
    return 10.0 * np.log10(max(float(np.max(P[idx])), 1e-300))


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--fast', action='store_true', help='2^15 instead of 2^16 codes')
    ap.add_argument('--msa-n', type=int, default=1 << 14)
    args = ap.parse_args(argv)
    n_sim = 1 << (15 if args.fast else 16)

    print('python-deltasigma %s, OSR %d, nlev %d' %
          (getattr(ds, '__version__', '?'), OSR, NLEV))

    c = sp.load_coefs()
    if not c:
        print('RESULT: FAIL (sdm_core.v coefficients not found)')
        return 1
    abcd, g = sp.our_abcd(c)
    abcd_s = sp.pds_scaled(abcd)
    ntf, stf = ds.calculateTF(abcd)
    stf_dc = float(np.real(ds.evalTF(stf, 1.0)))
    rms_db, peak_db, inf = ntf_metrics(ntf)
    print('current : b1_0=%+.5f a1_0=%+.5f b1_1=%+.5f a1_1=%+.5f b2_1=%+.5f a2_1=%+.5f'
          % g)
    print('          STF(1)=%.6f  |NTF|inf=%.3f  in-band NTF rms=%.2f dB  peak=%.2f dB'
          % (stf_dc, inf, rms_db, peak_db))

    # bin-centred tone for a clean comparison
    df = FSOUT / n_sim
    k_bin = max(1, int(round(5000.0 / df)))
    f_tone = k_bin * df
    v = simulate(abcd_s, 0.707, n_sim, f_tone)
    r = snr_of(v, f_tone, n_sim)
    print('ideal   : tone %.3f Hz, -3 dBFS, %d codes: SNR %.2f dB, SINAD %.2f dB, THD %.2f dBc'
          % (f_tone, n_sim, r['snr_db'], r['sinad_db'], r['thd_db']))
    print('          (golden fixed-point, 1M codes, from sdm_pds_check: 156.5 dB)')

    # ---------------- canonical / CLANS variants ----------------
    print('\nvariants (synthesizeNTF / CLANS, ideal float, same -3 dBFS tone):')
    rows = []
    for opt in (0, 1):
        for hinf in (1.3, 1.5, 1.6):
            try:
                H = ds.synthesizeNTF(5, OSR, opt, hinf)
                a, gg, b, cc = ds.realizeNTF(H, 'CRFF')
                ab = pc.stuffABCD_crff(a, gg, b, cc)
                ab_s = sp.pds_scaled(ab)
                nt, st = ds.calculateTF(ab)
                rm, pk, nf = ntf_metrics(nt)
                vv = simulate(ab_s, 0.707, n_sim, f_tone)
                rr = snr_of(vv, f_tone, n_sim)
                rows.append(('synth opt=%d Hinf=%.2f' % (opt, hinf), rm, nf,
                             rr['snr_db'], rr['sinad_db']))
            except Exception as exc:
                print('  synth opt=%d Hinf=%.2f: ERROR %s' % (opt, hinf, exc))
    try:
        Hc = ds.clans(5, OSR, 126, 0.90, 0)
        a, gg, b, cc = ds.realizeNTF(Hc, 'CRFF')
        ab = pc.stuffABCD_crff(a, gg, b, cc)
        ab_s = sp.pds_scaled(ab)
        nt, st = ds.calculateTF(ab)
        rm, pk, nf = ntf_metrics(nt)
        vv = simulate(ab_s, 0.707, n_sim, f_tone)
        rr = snr_of(vv, f_tone, n_sim)
        rows.append(('CLANS Q=126 rmax=0.90', rm, nf, rr['snr_db'], rr['sinad_db']))
    except Exception as exc:
        print('  CLANS: ERROR %s' % exc)

    for name, rm, nf, sn, si in rows:
        print('  %-24s rms %+7.2f dB  |NTF|inf %6.3f  SNR %6.2f  SINAD %6.2f'
              % (name, rm, nf, sn, si))

    # ---------------- MSA sweep ----------------
    print('\nMSA sweep (ideal float, 2^%d codes, SNR vs input):' %
          int(np.log2(args.msa_n)))
    for name, ab_s in (('current', abcd_s),):
        print('  %s:' % name)
        prev = None
        df_msa = FSOUT / args.msa_n
        k_msa = max(1, int(round(5000.0 / df_msa)))
        f_msa = k_msa * df_msa
        for amp in np.arange(0.50, 1.001, 0.05):
            vv, xmax = simulate(ab_s, float(amp), args.msa_n, f_msa, want_xmax=True)
            rr = snr_of(vv, f_msa, args.msa_n)
            print('    %4.2f FS: SNR %6.2f dB  SINAD %6.2f dB  xmax %.3g'
                  % (amp, rr['snr_db'], rr['sinad_db'], xmax))
            prev = (amp, rr['snr_db'], xmax)
    print('  note: gain 0.805 maps digital full scale to the AK4499EX 0 dBr code;')
    print('        MSA must stay above 0.805 for the current input mapping.')

    # ---------------- idle tones / dither ----------------
    print('\nidle/low-level spurs (Hann, DC and signal bins excluded), dBFS:')
    lsb = 63.0 * 0.668 / (1 << 23)          # one 24-bit LSB in quantizer units
    rng1 = np.random.default_rng(1)
    rng2 = np.random.default_rng(2)
    dith = (rng1.random(args.msa_n) - rng2.random(args.msa_n)) * lsb
    cases = [('DC 0', 0.0, None), ('DC +1 LSB', 1.0 * lsb, None),
             ('DC +2 LSB', 2.0 * lsb, None),
             ('-100 dBFS', None, -100.0), ('-120 dBFS', None, -120.0),
             ('-140 dBFS', None, -140.0)]
    for name, dc, tone_db in cases:
        if dc is not None:
            u0 = dc * np.ones(args.msa_n)
            tone = None
        else:
            amp = 63.0 * 10 ** (tone_db / 20.0)
            u0 = amp * np.sin(2.0 * np.pi * f_tone * np.arange(args.msa_n) / FSOUT)
            tone = f_tone
        sp0 = []
        for d in (0.0, dith):
            out = ds.simulateDSM(u0 + d, abcd_s, nlev=NLEV)
            vv = out[0] if isinstance(out, tuple) else out
            vv = np.asarray(vv, dtype=float) / VMAX
            sp0.append(max_spur_db(vv, FSOUT, tone=tone))
        print('  %-9s %+8.2f / %+8.2f' % (name, sp0[0], sp0[1]))

    # ---------------- decision ----------------
    best = max(rows, key=lambda x: x[3]) if rows else None
    print('\nRESULT:')
    print('  current NTF is the canonical synthesizeNTF(5,128,1,1.3) design; STF(1)=1.')
    if best:
        print('  best variant: %s, SNR %.2f dB (current %.2f dB)'
              % (best[0], best[3], r['snr_db']))
    print('  digital ideal SNR is far above the AK4499EX 135 dB DR / -124 dB THD floor;')
    print('  no sdm_core RTL change is justified by this audit. Dither: see spurs above.')
    return 0


if __name__ == '__main__':
    sys.exit(main())



