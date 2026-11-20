# -*- coding: utf-8 -*-
"""PCM5102A path v2: CIC(4,32) @ 5.6448 MHz -> 176.4 kHz, then two decimating halfbands
-> 88.2 kHz -> 44.1 kHz.

STATUS (20.11.2026): passband verified, alias figure NOT yet valid.
  * Both halfbands use the deterministic Kaiser windowed-sinc (remez does not converge at
    high stopband targets - see gen_hb191.py). Measured passband: HB1 (63 taps) +-0.0000 dB,
    HB2 (191 taps) +-0.000007 dB.
  * Composite passband vs 1 kHz: -0.01 dB at 2k, -0.18 at 10k, -0.74 at 20k - i.e. the
    whole residual tilt is the CIC itself, at R=32 instead of -12.6 dB at R=128.
  * The "worst aggressor" line is NOT usable: for frequencies above fs/2 the freqz lookup
    clamps to the last bin, so the fold model has to be built properly (multirate sim)
    before quoting an alias number.

Run:  python pcm5102a_cic32_model.py
"""
import numpy as np
from scipy.signal import freqz

FS_SDM = 5.6448e6
R_CIC, N_CIC = 32, 4
FS1, FS2, FS3 = FS_SDM / R_CIC, FS_SDM / R_CIC / 2, FS_SDM / R_CIC / 4
F_PASS = 20000.0


def cic_db(f, R=R_CIC, N=N_CIC, fs=FS_SDM):
    f = np.asarray(f, dtype=float)
    x = np.pi * f * R / fs
    r = np.where(np.abs(x) < 1e-12, 1.0, np.sin(x) / (R * np.sin(np.maximum(x / R, 1e-15))))
    return 20 * np.log10(np.abs(r) ** N)


def hb(L, fs, a_db=120.0):
    n = np.arange(L)
    core = 0.5 * np.sinc(0.5 * (n - (L - 1) / 2.0))
    beta = 0.1102 * (a_db - 8.7)
    w = np.i0(beta * np.sqrt(np.clip(1 - ((n - (L - 1) / 2.0) / ((L - 1) / 2.0)) ** 2, 0, 1))) / np.i0(beta)
    h = core * w
    h[1::2] = 0.0                       # halfband parity: odd taps are zero ...
    h[(L - 1) // 2] = 0.5               # ... including the centre, so restore it after
    return h


def db_at(h, fs, f):
    w, H = freqz(h, worN=1 << 16, fs=fs)
    return 20 * np.log10(np.maximum(np.abs(H[np.argmin(np.abs(w - f))]), 1e-15))


def band_stats(h, fs, f_pass):
    w, H = freqz(h, worN=1 << 16, fs=fs)
    m = 20 * np.log10(np.maximum(np.abs(H), 1e-15))
    pb = m[w <= f_pass]
    return pb.min(), pb.max()


if __name__ == '__main__':
    hb1 = hb(63, FS1)          # 176.4 -> 88.2, stopband from 68.2 kHz
    hb2 = hb(191, FS2)         # 88.2 -> 44.1, stopband from 24.1 kHz

    tones = np.array([1000, 2000, 4000, 6000, 8000, 10000, 12000, 14000, 16000, 18000, 20000], float)
    comp = np.array([cic_db(f) + db_at(hb1, FS1, f) + db_at(hb2, FS2, f) for f in tones])
    ref = comp[0]
    print('CIC(4,32): %+0.2f dB at 20 kHz' % cic_db(20000.0))
    print('\ncomposite, 0 dB = 1 kHz')
    for f, c in zip(tones, comp):
        print('  %5.1f kHz : %+7.2f dB' % (f / 1e3, c - ref))
    mn, mx = band_stats(hb1, FS1, F_PASS)
    print('\nHB1 (63 taps): passband %+0.4f .. %+0.4f dB, stopband >= %.1f kHz: %.1f dB'
          % (mn, mx, (FS2 - F_PASS) / 1e3, -db_at(hb1, FS1, (FS2 - F_PASS + 1000))))
    mn2, mx2 = band_stats(hb2, FS2, F_PASS)
    print('HB2 (191 taps): passband %+0.6f .. %+0.6f dB' % (mn2, mx2))

    # worst aggressor above 20 kHz that can fold into 0..20 kHz
    worst = -999.0
    for fa in np.linspace(20000, FS1, 4000):
        att = cic_db(fa) + db_at(hb1, FS1, fa)
        a1 = abs(fa - round(fa / FS2) * FS2)
        if a1 > 20000:
            continue
        att += db_at(hb2, FS2, a1)          # second stage sees the folded tone
        worst = max(worst, att)
    print('\nworst aggressor (>=20 kHz) reaching the output band: %+.1f dB' % worst)
