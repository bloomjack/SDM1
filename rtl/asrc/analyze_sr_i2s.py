"""Decode an I2S stream from a sigrok .sr capture (asrc hardware bring-up).

Usage: python analyze_sr_i2s.py <file.sr> [bck_ch lrck_ch din_ch] [fs_out]

Defaults: BCK=D14, LRCK=D12, DIN=D13 (transport wired to the last LA channels),
fs_out = 48000. Handles any unitsize (1 byte for <=8 channels, 2 for 9..16).
Prints LRCK/BCK rates, frame count, per-channel amplitude/SNR at 1 kHz and
checks L vs R polarity.
"""
import sys
import zipfile
import numpy as np


def load(path):
    z = zipfile.ZipFile(path)
    meta = z.read('metadata').decode('utf-8', 'replace')
    names = [l for l in meta.split('\n') if l.startswith('probe') or l.lower().startswith('samplerate')]
    print('\n'.join(names[:6]))
    raw = z.read('logic-1-1')
    return raw, meta


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else r'C:\Users\HOME\AppData\Local\Temp\kilo\now16.sr'
    bck_c = int(sys.argv[2]) if len(sys.argv) > 2 else 14
    lr_c = int(sys.argv[3]) if len(sys.argv) > 3 else 12
    din_c = int(sys.argv[4]) if len(sys.argv) > 4 else 13
    fs_out = float(sys.argv[5]) if len(sys.argv) > 5 else 48000.0
    fs_sr = 25e6

    raw, meta = load(path)
    chans = len([l for l in meta.split('\n') if l.startswith('probe')])
    us = 1 if chans <= 8 else 2
    dt = np.uint8 if us == 1 else '<u2'
    u = np.frombuffer(raw, dtype=dt)
    n = len(u)
    dur = n / fs_sr
    print('channels %d, unitsize %d, samples %d (%.2f ms)' % (chans, us, n, dur * 1e3))

    def bit(c):
        return ((u >> c) & 1).astype(np.uint8)

    bck, lrck, din = bit(bck_c), bit(lr_c), bit(din_c)
    up = np.flatnonzero((bck[1:] == 1) & (bck[:-1] == 0)) + 1
    lrup = np.flatnonzero((lrck[1:] == 1) & (lrck[:-1] == 0)) + 1
    print('BCK edges %d -> %.1f Hz (duty %.3f)' % (len(up), fs_sr * len(up) / n / 2, bck.mean()))
    print('LRCK edges %d -> %.1f Hz (duty %.3f)' % (len(lrup), fs_sr * len(lrup) / n / 2, lrck.mean()))

    lr_at = lrck[up]
    starts = np.flatnonzero((lr_at[1:] == 0) & (lr_at[:-1] == 1)) + 1   # R->L edge
    L, R = [], []
    for s in starts:
        if s + 64 > len(up):
            break
        def val(b):
            v = 0
            for x in b[1:25]:
                v = (v << 1) | int(x)
            return v - (1 << 24) if v & 0x800000 else v
        L.append(val(din[up[s:s + 32]]))
        R.append(val(din[up[s + 32:s + 64]]))
    L = np.array(L)
    R = np.array(R)
    print('frames %d' % len(L))
    if len(L) < 64:
        print('too few frames')
        return

    t = np.arange(len(L)) / fs_out
    A = np.column_stack([np.sin(2 * np.pi * 1000 * t), np.cos(2 * np.pi * 1000 * t), np.ones_like(t)])
    for nm, x in (('L', L), ('R', R)):
        c, *_ = np.linalg.lstsq(A, x.astype(float), rcond=None)
        r = x - A @ c
        amp = np.hypot(c[0], c[1]) / (1 << 23)
        snr = 10 * np.log10(np.sum((A[:, :2] @ c[:2]) ** 2) / np.sum(r ** 2))
        w = np.blackman(len(x))
        s = np.abs(np.fft.rfft(x * w))
        f = np.fft.rfftfreq(len(x), 1 / fs_out)
        k = np.argmax(s[1:]) + 1
        print('%s: amp %.3f FS, SNR@1kHz %.1f dB, peak %.1f Hz' % (nm, amp, snr, f[k]))
    n = min(len(L), len(R))
    print('R == -L: %d/%d' % (int(np.sum(R[:n] == -L[:n])), n))


if __name__ == '__main__':
    main()
