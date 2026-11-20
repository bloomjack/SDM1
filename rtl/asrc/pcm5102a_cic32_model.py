# -*- coding: utf-8 -*-
"""PCM5102A path v2: CIC(4,32) @5.6448 MHz -> 176.4 kHz, then two decimating halfbands
-> 88.2 kHz -> 44.1 kHz. Designs the halfbands, checks the composite passband and the
worst-case alias before any RTL.

STATUS (20.11.2026): WIP - the halfband construction in this script is wrong. The CIC part
is solid (droop at 20 kHz is only -0.74 dB at R=32 versus -12.67 dB at R=128, which is the
whole point of the change), but the composite reads -6.7 dB at 15 kHz and -8.4 dB at 20 kHz,
i.e. the designed halfbands are not flat, so the numbers must not be used for design.

Next step: build the halfbands with the *validated* path from gen_hb191.py (remez with
weight=[1, 1e-9], bands [0, 2*f_pass/fs, 2*f_stop/fs, 1], then h[0::2] = g/2, centre 0.5)
and re-check the composite; gen_hb191.py already proves that construction gives 136.9 dB
stopband and a flat passband at 88.2 -> 44.1 kHz.

Run:  python pcm5102a_cic32_model.py
"""
import numpy as np
from scipy.signal import remez, freqz

FS_SDM = 5.6448e6
R_CIC, N_CIC = 32, 4
FS1 = FS_SDM / R_CIC          # 176.4 kHz
FS2 = FS1 / 2                 # 88.2 kHz
FS3 = FS2 / 2                 # 44.1 kHz
F_PASS = 20000.0


def cic_db(f, R=R_CIC, N=N_CIC, fs=FS_SDM):
    f = np.asarray(f, dtype=float)
    x = np.pi * f * R / fs
    with np.errstate(invalid='ignore', divide='ignore'):
        r = np.sin(x) / (R * np.sin(x / R))
    r = np.where(np.abs(x) < 1e-12, 1.0, r)
    return 20 * np.log10(np.abs(r) ** N)


def hb_decim(L, fs, f_pass, f_stop, atten_w=1.0):
    """Linear-phase halfband for decimation by 2: non-zero taps at even offsets + centre."""
    n = (L + 1) // 2
    g = remez(n, [0, 2 * f_pass / fs, 2 * f_stop / fs, 1.0], [1, 0],
              weight=[1, atten_w], fs=2, maxiter=600)
    h = np.zeros(L)
    h[0::2] = g / 2.0
    h[(L - 1) // 2] = 0.5
    return h


def resp_db(h, f, fs):
    w, H = freqz(h, worN=1 << 16, fs=fs)
    return np.interp(f, w, 20 * np.log10(np.maximum(np.abs(H), 1e-15)))


if __name__ == '__main__':
    tones = np.array([1000, 5000, 10000, 15000, 18000, 20000], dtype=float)

    # stage 1: 176.4 -> 88.2. Alias from f_a lands at |f_a - 88200|, so the stopband has to
    # start at 88200 - 20000 = 68200 Hz (a wide transition -> a short filter).
    hb1 = hb_decim(31, FS1, F_PASS, 0.5 * FS1 - F_PASS)
    # stage 2: 88.2 -> 44.1, the real anti-alias filter
    hb2 = hb_decim(191, FS2, F_PASS, 24100.0)

    print('CIC(4,32) alone:')
    for f in tones:
        print('  %5.1f kHz : %+7.2f dB' % (f / 1e3, cic_db(f)))
    print('\ncomposite (CIC + HB1 + HB2), 0 dB = DC:')
    comp = np.zeros_like(tones)
    for i, f in enumerate(tones):
        comp[i] = cic_db(f) + resp_db(hb1, np.array([f]), FS1)[0] + resp_db(hb2, np.array([f]), FS2)[0]
    for i, f in enumerate(tones):
        print('  %5.1f kHz : %+7.2f dB' % (f / 1e3, comp[i]))
    print('\n  flatness 1..20 kHz: %+.2f .. %+.2f dB' % (comp.min(), comp.max()))

    # aliasing: content 0..176.4 folded back by the two decimations, worst case in 0..20 kHz
    f = np.linspace(0, 20000, 401)
    worst = -999.0
    for fa in np.linspace(20000, FS1, 2000):          # aggressor in the first stage
        a1 = abs(fa - round(fa / FS2) * FS2)          # after the first decimation
        if a1 > 20e3:
            continue
        att = cic_db(fa) + resp_db(hb1, np.array([fa]), FS1)[0]
        worst = max(worst, att)
    print('\nworst surviving aggressor above 20 kHz (after CIC+HB1, landing < 20 kHz): %+.1f dB'
          % worst)
    print('HB1: %d taps, HB2: %d taps' % (np.count_nonzero(hb1), np.count_nonzero(hb2)))
