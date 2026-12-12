#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Check the 43-tap 2:1 halfband decimator (asrc_dec2 / dec2_coef.v).

Coefficients: c[j] = h[2j] = h[42-2j], j=0..10, centre h[21], Q1.26.
The filter is used for 176.4/192 kHz input before the x16 ASRC cascade.

Run: py -3.10 rtl/tools/dec2_check.py
"""

import numpy as np

C = np.array([2, -229, 2662, -15956, 65711, -209773, 556280,
              -1290603, 2770955, -6101341, 20999509], dtype=float)
CENTER = 33554430.0
Q = float(1 << 26)


def response(fs, nfft=1 << 16):
    h = np.zeros(43)
    for j, c in enumerate(C):
        h[2 * j] = c / Q
        h[42 - 2 * j] = c / Q
    h[21] = CENTER / Q
    H = np.fft.rfft(h, nfft)
    f = np.fft.rfftfreq(nfft, 1.0 / fs)
    return f, np.abs(H), h


def main():
    h = np.zeros(43)
    for j, c in enumerate(C):
        h[2 * j] = c / Q
        h[42 - 2 * j] = c / Q
    h[21] = CENTER / Q
    print('taps %d, sum(h) = %.9f, 2*sum(c)+centre = %.0f (2^26 = %.0f)'
          % (len(h), h.sum(), 2 * C.sum() + CENTER, Q))
    for fs in (192000.0, 176400.0):
        f, H, _ = response(fs)
        H0 = H[0]
        passband = f <= 20000.0
        alias = (f >= fs / 2.0 - 20000.0) & (f <= fs / 2.0)
        droop = 20.0 * np.log10(np.min(H[passband]) / H0 + 1e-30)
        stop = 20.0 * np.log10(np.max(H[alias]) / H0 + 1e-30)
        fstop = f[alias][int(np.argmax(H[alias]))]
        print('fs %.0f: passband min %+.2e dB, alias max %.1f dB at %.1f kHz'
              % (fs, droop, stop, fstop / 1000.0))
    print('expected from asrc_dec2.v header: alias -142.8 dB at 192k/176.4k,')
    print('passband flat to ~1e-6 dB. No coefficient change is proposed.')


if __name__ == '__main__':
    main()
