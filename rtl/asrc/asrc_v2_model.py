# -*- coding: utf-8 -*-
"""ASRC v2 feasibility model: single fractional-delay kernel at the INPUT rate.

Quantifies, before any RTL, what the ideal architecture costs and what it buys.

  Current chain (x16 halfband cascade + 6-tap Lagrange on the dense grid) has no
  anti-alias filter at fs_out/2: input content above 22.05 kHz folds into the output
  band at full level. This model designs the alternative - one symmetric windowed-sinc
  kernel evaluated at the output instants on the INPUT samples - and measures alias,
  passband error and the RTL cost.

  Coefficient storage: polyphase table, P phases, LINEAR interpolation between phases
  (what the RTL would do: one ROM, no multiplier for the phase; error ~ (1/P)^2/8).

Run:  python asrc_v2_model.py
"""
import numpy as np

FS_OUT = 44100.0
CLK = 112.896e6
A_DB = 80.0
P = 64
F_STOP = 22050.0


def kaiser_beta(a_db):
    return 0.1102 * (a_db - 8.7)


def design(fs_in, f_pass=20000.0, a_db=A_DB):
    fc = min(fs_in, FS_OUT) / 2.0
    df = max(fc - f_pass, fc * 0.10)
    n = int(np.ceil((a_db - 8.0) / (2.285 * 2 * np.pi * df / fs_in)))
    n = n + (n & 1)
    n = max(n, 16)
    k0 = (n - 1) / 2.0
    beta = kaiser_beta(a_db)

    def h(x):
        s = 2.0 * fc / fs_in
        x = np.asarray(x, dtype=float)
        core = np.sinc(s * x) * s
        w = np.where(np.abs(x) <= k0,
                     np.i0(beta * np.sqrt(np.clip(1 - (x / k0) ** 2, 0, 1))) / np.i0(beta), 0.0)
        return core * w

    return dict(n=n, k0=k0, h=h, fc=fc, df=df, fs_in=fs_in, f_pass=f_pass)


def phase_table(d, p=P):
    n, k0, h = d['n'], d['k0'], d['h']
    j = np.arange(n)
    return np.array([h(k0 + i / p - j) for i in range(p + 1)])


def coefficient(tab, mu, p=P):
    x = mu * p
    i0 = int(np.floor(x))
    if i0 >= p:
        return tab[p]
    a = x - i0
    return tab[i0] * (1 - a) + tab[i0 + 1] * a


def run(d, tab, f_tone, n_out=4096, amp=1.0):
    n, k0 = d['n'], d['k0']
    m = np.arange(n_out) + 1000
    u = m * (d['fs_in'] / FS_OUT)
    n0 = np.floor(u).astype(int) - int(round(k0))
    mu = u - np.floor(u)
    nn = n0.max() + n + 4
    x = amp * np.sin(2 * np.pi * f_tone * np.arange(nn) / d['fs_in'])
    y = np.empty(n_out)
    for i in range(n_out):
        y[i] = np.dot(coefficient(tab, mu[i]), x[n0[i]:n0[i] + n])
    return y


def level_at(y, f, half_bins=2):
    """Peak level around f (max over a few bins) - avoids Hann scalloping."""
    w = np.hanning(len(y))
    s = np.abs(np.fft.rfft(y * w)) / (np.sum(w) / 2)
    fr = np.fft.rfftfreq(len(y), 1 / FS_OUT)
    i = int(np.argmin(np.abs(fr - f)))
    lo, hi = max(0, i - half_bins), min(len(s), i + half_bins + 1)
    return 20 * np.log10(max(s[lo:hi].max(), 1e-12))


def rms_db(y):
    return 20 * np.log10(max(np.sqrt(np.mean(y ** 2)), 1e-12))


def alias_report(fs_in, tones=(23e3, 24e3, 30e3, 40e3, 60e3), f_pass=20000.0):
    d = design(fs_in, f_pass)
    tab = phase_table(d)
    print('fs_in=%6.1f kHz  fc=%5.2f kHz  df=%5.2f kHz  N=%3d taps  ROM=%6.1f kbit'
          % (fs_in / 1e3, d['fc'] / 1e3, d['df'] / 1e3, d['n'],
             (P + 1) * (d['n'] // 2) * 18 / 1024.0))
    worst = -999.0
    for f in tones:
        if f <= d['fc']:
            continue
        y = run(d, tab, f, n_out=4096)
        alias = abs(f - round(f / FS_OUT) * FS_OUT)
        lvl = level_at(y, alias)
        worst = max(worst, lvl)
        print('    tone %5.1f kHz -> alias %5.2f kHz : %7.1f dBFS' % (f / 1e3, alias / 1e3, lvl))
    print('    worst alias: %6.1f dBFS' % worst)


def passband_report(fs_in, tones=(1000., 10000., 18000., 20000.), f_pass=20000.0):
    d = design(fs_in, f_pass)
    tab = phase_table(d)
    ref = None
    out = []
    for f in tones:
        if f >= d['fc']:
            out.append((f, None))
            continue
        y = run(d, tab, f, n_out=4096)
        lvl = rms_db(y)
        if ref is None:
            ref = lvl
        out.append((f, lvl - ref))
    print('fs_in=%6.1f kHz  fc=%5.2f  N=%3d  passband vs 1 kHz:' % (fs_in / 1e3, d['fc'] / 1e3, d['n']),
          '  '.join(('%5.1fk %+0.3f dB' % (f / 1e3, v)) if v is not None else ('%5.1fk  stop' % (f / 1e3))
                    for f, v in out))


def cycles(n_taps):
    outs = FS_OUT * 2
    ops = (n_taps // 2) * 2 + (n_taps // 2)     # pair add + MAC + lerp share
    return outs * ops / CLK * 100.0


def rom_kbit(n_taps):
    return (P + 1) * (n_taps // 2) * 18 / 1024.0


if __name__ == '__main__':
    print('=== alias check, passband to 20 kHz (transition 20 -> 22.05) ===')
    for fs in (48000.0, 88200.0, 96000.0, 176400.0, 192000.0):
        alias_report(fs)
    print()
    print('=== passband (RMS ratio, no scalloping) ===')
    for fs in (32000.0, 44100.0, 48000.0, 96000.0, 192000.0):
        passband_report(fs)
    print()
    print('=== cost of the 3-kernel plan (48 / 96 / 32 kHz), P=%d ===' % P)
    tot_rom = 0.0
    for fs in (32000.0, 48000.0, 96000.0):
        d = design(fs)
        tot_rom += rom_kbit(d['n'])
        print('  fs_in=%6.1f kHz N=%3d  ROM=%6.1f kbit  cycles=%4.1f %%'
              % (fs / 1e3, d['n'], rom_kbit(d['n']), cycles(d['n'])))
    print('  total ROM = %.1f kbit = %.0f BSRAM blocks (18 kbit each)' % (tot_rom, tot_rom / 18.0))
    print()
    print('=== wider transition 18 -> 22.05 kHz: what it costs ===')
    for fs in (48000.0, 96000.0):
        d1 = design(fs, 20000.0)
        d2 = design(fs, 18000.0)
        print('  fs_in=%6.1f: N(20k)=%3d ROM=%5.1f kbit  |  N(18k)=%3d ROM=%5.1f kbit  (x%.2f)'
              % (fs / 1e3, d1['n'], rom_kbit(d1['n']), d2['n'], rom_kbit(d2['n']),
                 d2['n'] / float(d1['n'])))
