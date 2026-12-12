#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Check the x128 interpolation cascade (interp_coeffs.txt) against Ch. 14.

Impulse response of the polyphase halfband cascade, then:
  * DC gain
  * passband droop at 20 kHz
  * worst image/stopband level in 24.1 kHz .. 1 MHz
The coefficients are the stored odd-phase Q1.17 values used by dt_model_st.py
and interp_coeffs.v; the full prototype length is 2*len(c)+1.

Run:  py -3.10 rtl/tools/interp_check.py
"""

import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.dirname(HERE)
FS = 44100.0
OSR = 128
FC = 17


def load_coeffs(path=None):
    path = path or os.path.join(RTL, 'interp_coeffs.txt')
    lines = [l for l in open(path, encoding='ascii').read().splitlines() if l.strip()]
    return [[int(v) for v in l.split()] for l in lines]


def cascade_float(x, coeffs):
    y = np.asarray(x, dtype=float)
    for c in coeffs:
        cc = np.asarray(c, dtype=float) / float(1 << FC)
        L = len(y)
        even = np.convolve(y, cc, mode='full')[:L]
        odd = np.r_[np.zeros(len(c) // 2 - 1), y][:L]
        out = np.empty(2 * L)
        out[0::2] = even
        out[1::2] = odd
        y = out
    return y


def main():
    coeffs = load_coeffs()
    print('interp_coeffs.txt: %d stages' % len(coeffs))
    for i, c in enumerate(coeffs):
        print('  stage %d: stored c %3d, full prototype %3d taps, sum(c) %d'
              % (i, len(c), 2 * len(c) + 1, int(np.sum(c))))

    n = 2048
    x = np.zeros(n)
    x[0] = 1.0
    y = cascade_float(x, coeffs)
    H = np.fft.rfft(y)
    f = np.fft.rfftfreq(len(y), 1.0 / (FS * OSR))
    H0 = abs(H[0]) / float(OSR)
    H0db = 20.0 * np.log10(H0 + 1e-30)

    def at(freq):
        k = int(np.argmin(np.abs(f - freq)))
        return abs(H[k]) / float(OSR)

    droop20 = 20.0 * np.log10((at(20000.0) + 1e-30) / (H0 + 1e-30))
    # first image of a 20 kHz tone is at 44.1-20 = 24.1 kHz; stopband from there
    mask = (f >= 24100.0) & (f <= 1.0e6)
    stop = 20.0 * np.log10((np.max(np.abs(H[mask])) / float(OSR) + 1e-30) / (H0 + 1e-30))
    stop_f = f[mask][int(np.argmax(np.abs(H[mask]) / float(OSR)))]

    print('impulse: %d in -> %d out' % (n, len(y)))
    print('DC gain      : %+.2f dB' % H0db)
    print('droop @20 kHz: %+.3f dB' % droop20)
    print('stopband max : %+.1f dB at %.1f kHz (24.1 kHz .. 1 MHz)'
          % (stop, stop_f / 1000.0))
    print('verdict: passband/stopband are those of the existing Kaiser halfband')
    print('         design; no coefficient change is proposed here.')
    return 0


if __name__ == '__main__':
    sys.exit(main())


