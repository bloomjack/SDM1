#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Spectral estimation for delta-sigma captures, following Pavan/Schreier/Temes,
"Understanding Delta-Sigma Data Converters", 2nd ed., Appendix A.

Why this file exists
--------------------
The old ad-hoc FFT checks used a rectangular window and no noise-bandwidth
correction.  Appendix A shows that this can understate SNR by >20 dB because the
window skirts fill in the noise notch.  This tool implements the book's recipe:

  * window: rect / hann / hann^2 / blackman-harris
  * sine-wave-scaled FFT: X = fft(w*x) / (sum(w)/2)
  * equivalent noise bandwidth: NBW = N * sum(w^2) / sum(w)^2   [bins]
  * signal bins: 1 (rect), 3 (hann), 5 (hann^2), 7 (blackman-harris)
  * in-band bins: 0..floor(N*band/fs), signal bins excluded
  * SNR: signal / remaining noise (harmonics excluded)
  * SINAD: signal / (noise + distortion)
  * THD: harmonics / signal
  * SFDR: largest in-band spur / signal
  * optional averaging of several windowed segments (Welch)

Inputs: PCM WAV (16/24/32-bit), .npy, or raw with --raw/--dtype/--scale.
No scipy dependency: numpy + wave only.

Examples
--------
  python spec_est.py ..\\docs\\captures_2026-12-02\\mbd_dg.wav --tone 997
  python spec_est.py capture.wav --window hann2 --nfft 16384 --avg 4
  python spec_est.py sim.npy --fs 5644800 --band 20000 --tone 1000
"""

import argparse
import os
import sys
import wave

import numpy as np


def read_wav(path, channel=0):
    """Read PCM WAV (8/16/24/32-bit). Returns (float samples, fs)."""
    with wave.open(path, 'rb') as w:
        nch = w.getnchannels()
        sw = w.getsampwidth()
        fs = w.getframerate()
        n = w.getnframes()
        raw = w.readframes(n)
    if sw == 1:
        x = (np.frombuffer(raw, dtype=np.uint8).astype(np.float64) - 128.0) / 128.0
    elif sw == 2:
        x = np.frombuffer(raw, dtype='<i2').astype(np.float64) / 32768.0
    elif sw == 3:
        b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3).astype(np.int32)
        v = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
        v = np.where(v >= (1 << 23), v - (1 << 24), v)
        x = v.astype(np.float64) / float(1 << 23)
    elif sw == 4:
        x = np.frombuffer(raw, dtype='<i4').astype(np.float64) / float(1 << 31)
    else:
        raise ValueError('unsupported WAV sample width: %d bytes' % sw)
    if nch > 1:
        x = x.reshape(-1, nch)[:, channel]
    return x, fs


def make_window(name, n):
    """Return (window, nominal signal bins) for Appendix A windows."""
    k = np.arange(n, dtype=np.float64)
    if name == 'rect':
        return np.ones(n), 1
    if name == 'hann':
        return 0.5 - 0.5 * np.cos(2.0 * np.pi * k / (n - 1)), 3
    if name == 'hann2':
        w = 0.5 - 0.5 * np.cos(2.0 * np.pi * k / (n - 1))
        return w * w, 5
    if name in ('blackman-harris', 'bh', 'blackmanharris'):
        # 4-term Blackman-Harris (92 dB side lobes)
        a = (0.35875, 0.48829, 0.14128, 0.01168)
        w = (a[0]
             - a[1] * np.cos(2.0 * np.pi * k / (n - 1))
             + a[2] * np.cos(4.0 * np.pi * k / (n - 1))
             - a[3] * np.cos(6.0 * np.pi * k / (n - 1)))
        return w, 7
    raise ValueError('unknown window %r' % name)


def _one_sided_psd(seg, fs, window, nfft):
    """Sine-wave-scaled one-sided periodogram, same scaling as Appendix A."""
    w, nbins = make_window(window, nfft)
    w1 = np.sum(w)
    x = np.asarray(seg, dtype=np.float64)[:nfft]
    if len(x) < nfft:
        x = np.r_[x, np.zeros(nfft - len(x))]
    X = np.fft.rfft(w * x) / (w1 / 2.0)
    P = np.abs(X) ** 2
    nbw = nfft * np.sum(w * w) / (w1 * w1)       # equivalent noise bandwidth, bins
    f = np.fft.rfftfreq(nfft, 1.0 / fs)
    return P, f, nbw, nbins, w


def analyze(x, fs, band=20000.0, window='hann', nfft=0, tone=None,
            harmonics=10, sigbins=None, avg=0, overlap=0.5, channel=0):
    """Return a dict with the Appendix A metrics.

    SNR   : signal / (noise + distortion) (only the signal bins are removed)
    SINAD : signal / (noise + distortion) (only signal bins excluded)
    THD   : harmonics / signal
    SFDR  : largest in-band spur (signal bins excluded) / signal
    dBFS  : peak-referenced (0 dBFS = full-scale sine peak); rms = peak - 3.01 dB
    """
    x = np.asarray(x, dtype=np.float64)
    if len(x) < 64:
        raise ValueError('record too short')
    if nfft is None or nfft <= 0:
        nfft = 1 << int(np.floor(np.log2(len(x))))
    nfft = int(min(nfft, len(x)))

    used = 1
    if avg and avg > 1:
        step = max(1, int(round(nfft * (1.0 - overlap))))
        segs = [x[i:i + nfft] for i in range(0, len(x) - nfft + 1, step)]
        segs = segs[:avg]
        if not segs:
            segs = [x[:nfft]]
        acc = None
        for s in segs:
            P, f, nbw, nbins, w = _one_sided_psd(s, fs, window, nfft)
            acc = P if acc is None else acc + P
        P = acc / len(segs)
        used = len(segs)
    else:
        P, f, nbw, nbins, w = _one_sided_psd(x[:nfft], fs, window, nfft)

    k_band = int(np.floor(band / fs * nfft))
    k_band = max(1, min(k_band, len(P) - 1))
    inband = np.arange(1, k_band + 1)            # DC excluded

    # signal bin: given tone, else the largest in-band bin
    if tone is None:
        k0 = int(np.argmax(P[1:k_band + 1])) + 1
    else:
        k0 = int(round(float(tone) / fs * nfft))
        k0 = max(1, min(k0, k_band))
    if sigbins is None:
        sigbins = nbins
    half = max(0, sigbins // 2)
    sb = np.arange(max(1, k0 - half), min(len(P), k0 + half + 1))

    sig = float(np.sum(P[sb]))

    hb = []
    for h in range(2, harmonics + 1):
        kh = int(round(k0 * h))
        if kh > k_band:
            break
        hb.extend(range(max(1, kh - half), min(len(P), kh + half + 1)))
    hb = np.array(sorted(set(hb)), dtype=int)

    inband_p = float(np.sum(P[inband]))
    noise_all = max(inband_p - sig, 0.0)          # includes distortion
    harm = float(np.sum(P[hb])) if len(hb) else 0.0
    noise_rest = max(noise_all - harm, 0.0)

    eps = 1e-300
    snr = 10.0 * np.log10(sig / max(noise_all, eps)) if sig > 0 else float('-inf')
    sinad = 10.0 * np.log10(sig / max(noise_all, eps)) if sig > 0 else float('-inf')
    thd = 10.0 * np.log10(harm / max(sig, eps)) if harm > 0 else float('-inf')

    mask = np.ones(len(P), dtype=bool)
    mask[sb] = False
    spur_bins = inband[mask[inband]]
    if len(spur_bins):
        spur = float(np.max(P[spur_bins]))
        sfdr = 10.0 * np.log10(spur / max(sig, eps)) if sig > 0 else float('-inf')
        spur_bin = int(spur_bins[int(np.argmax(P[spur_bins]))])
        spur_hz = spur_bin * fs / nfft
    else:
        spur, sfdr, spur_bin, spur_hz = 0.0, float('-inf'), -1, float('nan')

    # peak-referenced dBFS (a full-scale sine peak is 1 -> 0 dBFS)
    sig_peak_dbfs = 10.0 * np.log10(max(sig, eps))
    sig_rms_dbfs = 10.0 * np.log10(max(sig / 2.0, eps))
    noise_dbfs = 10.0 * np.log10(max(noise_rest, eps))
    nbw_hz = nbw * fs / nfft

    return {
        'fs': fs,
        'nfft': nfft,
        'segments': used,
        'window': window,
        'nbw_bins': nbw,
        'nbw_hz': nbw_hz,
        'band': band,
        'bin_hz': fs / nfft,
        'k0': k0,
        'tone_hz': k0 * fs / nfft,
        'signal_bins': sigbins,
        'sig_peak_dbfs': sig_peak_dbfs,
        'sig_rms_dbfs': sig_rms_dbfs,
        'noise_dbfs': noise_dbfs,
        'snr_db': snr,
        'sinad_db': sinad,
        'thd_db': thd,
        'sfdr_db': sfdr,
        'spur_hz': spur_hz,
        'harm_bins': len(hb),
    }


def load_input(path, raw=False, dtype='float64', scale=1.0, channel=0):
    ext = os.path.splitext(path)[1].lower()
    if ext == '.npy':
        x = np.load(path).astype(np.float64).ravel()
        return x, None
    if raw:
        x = np.fromfile(path, dtype=dtype).astype(np.float64) * scale
        return x, None
    x, fs = read_wav(path, channel=channel)
    return x, fs


def main(argv=None):
    ap = argparse.ArgumentParser(description='Appendix A spectral estimation')
    ap.add_argument('file')
    ap.add_argument('--fs', type=float, default=0.0, help='sample rate (0 = from WAV)')
    ap.add_argument('--band', type=float, default=20000.0, help='in-band edge, Hz')
    ap.add_argument('--window', default='hann',
                    choices=['rect', 'hann', 'hann2', 'blackman-harris', 'bh'])
    ap.add_argument('--nfft', type=int, default=0, help='FFT length (0 = largest pow2)')
    ap.add_argument('--tone', type=float, default=None, help='tone frequency, Hz')
    ap.add_argument('--harmonics', type=int, default=10)
    ap.add_argument('--sigbins', type=int, default=None,
                    help='signal bins around the tone (default from window)')
    ap.add_argument('--avg', type=int, default=0, help='average this many segments')
    ap.add_argument('--overlap', type=float, default=0.5)
    ap.add_argument('--channel', type=int, default=0)
    ap.add_argument('--raw', action='store_true', help='raw PCM, not WAV/npy')
    ap.add_argument('--dtype', default='float64', help='raw dtype (numpy name)')
    ap.add_argument('--scale', type=float, default=1.0, help='raw sample scale')
    args = ap.parse_args(argv)

    x, fs = load_input(args.file, raw=args.raw, dtype=args.dtype,
                       scale=args.scale, channel=args.channel)
    if args.fs:
        fs = args.fs
    if not fs:
        ap.error('sample rate unknown: pass --fs')

    r = analyze(x, fs, band=args.band, window=args.window, nfft=args.nfft,
                tone=args.tone, harmonics=args.harmonics, sigbins=args.sigbins,
                avg=args.avg, overlap=args.overlap)

    print('file      : %s' % args.file)
    print('fs        : %.3f Hz   nfft %d   segments %d   window %s'
          % (r['fs'], r['nfft'], r['segments'], r['window']))
    print('bin       : %.4f Hz   tone %.3f Hz (bin %d)   signal bins %d'
          % (r['bin_hz'], r['tone_hz'], r['k0'], r['signal_bins']))
    print('NBW       : %.4f bins = %.4f Hz' % (r['nbw_bins'], r['nbw_hz']))
    print('tone      : %+.2f dBFS peak = %+.2f dBFS rms'
          % (r['sig_peak_dbfs'], r['sig_rms_dbfs']))
    print('SNR       : %.2f dB' % r['snr_db'])
    print('SINAD     : %.2f dB' % r['sinad_db'])
    print('THD       : %.2f dBc' % r['thd_db'])
    print('SFDR      : %.2f dBc  (spur %.1f Hz)' % (r['sfdr_db'], r['spur_hz']))
    return 0


if __name__ == '__main__':
    sys.exit(main())


