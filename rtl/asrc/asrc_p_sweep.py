# -*- coding: utf-8 -*-
"""How many stored phases does the kernel actually need?

The folded (N/2) layout is NOT valid for a fractional delay: for phase mu the tap
coefficients are h(K0+mu-j), whose symmetry axis is at K0+mu, so c[j] != c[N-1-j]
unless mu = 0. The table must therefore hold N taps per phase, which doubles storage,
so the phase count P becomes the knob that decides the ROM size.

Measured here (against the continuous prototype, which is what the RTL cannot do):
  alias of a 30/40 kHz tone, passband error at 20 kHz, for P = 16/32/64/128.
"""
import numpy as np
import asrc_v2_model as m

FS_OUT = m.FS_OUT


def table(d, p):
    n, k0, h = d['n'], d['k0'], d['h']
    j = np.arange(n)
    return np.array([h(k0 + i / p - j) for i in range(p + 1)])


def coeff(tab, mu, p):
    x = mu * p
    i0 = int(np.floor(x))
    if i0 >= p:
        return tab[p]
    a = x - i0
    return tab[i0] * (1 - a) + tab[i0 + 1] * a


def run(d, tab, f_tone, p, n_out=4096):
    n, k0 = d['n'], d['k0']
    mm = np.arange(n_out) + 1000
    u = mm * (d['fs_in'] / FS_OUT)
    n0 = np.floor(u).astype(int) - int(round(k0))
    mu = u - np.floor(u)
    x = np.sin(2 * np.pi * f_tone * np.arange(n0.max() + n + 4) / d['fs_in'])
    y = np.empty(n_out)
    for i in range(n_out):
        y[i] = np.dot(coeff(tab, mu[i], p), x[n0[i]:n0[i] + n])
    return y


def lvl(y, f, hb=2):
    w = np.hanning(len(y))
    s = np.abs(np.fft.rfft(y * w)) / (np.sum(w) / 2)
    fr = np.fft.rfftfreq(len(y), 1 / FS_OUT)
    i = int(np.argmin(np.abs(fr - f)))
    return 20 * np.log10(max(s[max(0, i - hb):i + hb + 1].max(), 1e-12))


print('fs_in=96k, N=%d; ROM = N*(P+1)*18 bit' % m.design(96000.)['n'])
print('%4s %10s %10s %10s %10s' % ('P', '30k->14.1', '40k->4.1', 'pass 20k', 'ROM kbit'))
for p in (16, 32, 64, 128):
    d = m.design(96000.)
    t = table(d, p)
    a30 = lvl(run(d, t, 30000., p), 14100.)
    a40 = lvl(run(d, t, 40000., p), 4100.)
    y20 = run(d, t, 20000., p)
    y1 = run(d, t, 1000., p)
    pb = 20 * np.log10(np.sqrt(np.mean(y20 ** 2)) / np.sqrt(np.mean(y1 ** 2)))
    rom = d['n'] * (p + 1) * 18 / 1024.0
    print('%4d %10.1f %10.1f %10.3f %10.1f' % (p, a30, a40, pb, rom))
