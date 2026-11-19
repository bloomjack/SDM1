"""ASRC data path reference: x16 halfband cascade -> dense ring buffer -> 6-sample window
-> Lagrange.  Bit-exact building blocks from asrc_model.py (rev B).   (verifier, 2026-11-19)

Position convention (the spec asrc_top must implement):
  * dense stream d[i], i = 0,1,2,... at 16*fs_in (output of the 4th halfband), absolute
    index i = number of dense samples written so far (the ring buffer stores d[i mod DEPTH]);
  * output phase phi (unsigned, FRAC = 40 fractional bits, units = dense samples):
        n  = phi >> FRAC                      (integer part)
        mu = (phi >> (FRAC - 24)) & 0xFFFFFF  (top 24 fractional bits, unsigned!)
        window = d[n-2], d[n-1], d[n], d[n+1], d[n+2], d[n+3]   (Lagrange nodes -2..3)
        y = lagrange(window, mu)              (mu = 0 -> exactly d[n])
    after each output: phi += R,  R = round(16 * fs_in / fs_out * 2^FRAC)  (the servo trims R);
  * a window is legal only when d[n+3] has already been written:  n + 3 <= W - 1,
    W = number of dense samples written. The servo keeps the slack S = (W - 1) - (n + 3)
    around S_TARGET (e.g. 48); the ring buffer must hold n-2 .. W-1 -> DEPTH >= 6 + S_max
    (+ a 16-sample burst) -> DEPTH = 128.
  * "the last 6 dense samples" (window = d[W-6..W-1]) is NOT this: it ties the position to
    the write pointer, so mu has no meaning and the position jumps by bursts of 16.

Usage: python3 asrc_resample_ref.py [--golden DIR]
  self-test: 44.1k -> 44.1k*(1+100ppm) and 48k -> 44.1k, 1 kHz and 19 kHz, prints SINAD/SFDR;
  --golden: writes resample_trace.txt (per output: W n mu d0..d5 y) for the asrc_top tb.
"""
import os
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import asrc_model as M  # noqa: E402

FRAC = 40
DEPTH = 128


def load_cascade():
    return [M.load_coef(os.path.join(HERE, 'asrc_coef_%d.v' % k)) for k in (1, 2, 3, 4)]


def resample(x, fs_in, fs_out, coefs=None, s_target=48, trace=None):
    """Feed-forward model with an ideal (open-loop) phase: R fixed = exact ratio.
    Returns output samples. trace: list to append (W, n, mu, window, y) tuples."""
    coefs = coefs or load_cascade()
    dense = M.hb_cascade(x, coefs)
    fq = M.lagrange_fixed()
    R = int(round(16.0 * fs_in / fs_out * (1 << FRAC)))
    phi = 2 << FRAC                              # first legal window starts at d[0]
    y = []
    # emulate the elastic: dense sample i becomes available at write count W = i + 1;
    # with an exact R the steady slack is constant, so we only check legality here.
    W = len(dense)
    while True:
        n = phi >> FRAC
        if n + 3 > W - 1:
            break
        mu = (phi >> (FRAC - 24)) & 0xFFFFFF
        win = dense[n - 2:n + 4]
        v = M.lagrange(win, mu, fq)
        y.append(v)
        if trace is not None:
            trace.append((n + 3 + s_target + 1, n, mu, win, v))
        phi += R
    return np.array(y, dtype=np.int64)


def sinad(y, f0, fs):
    """Fit a sine at f0 (least squares, with DC), return SINAD dB and residual."""
    t = np.arange(len(y)) / fs
    A = np.column_stack([np.sin(2 * np.pi * f0 * t), np.cos(2 * np.pi * f0 * t), np.ones_like(t)])
    coef, *_ = np.linalg.lstsq(A, y.astype(float), rcond=None)
    r = y - A @ coef
    return 10 * np.log10(np.sum((A[:, :2] @ coef[:2]) ** 2) / np.sum(r ** 2)), r, coef


def selftest():
    coefs = load_cascade()
    fq = M.lagrange_fixed()
    # 1) mu = 0 and integer ratio 16 (no resampling): output must equal every 16th dense sample
    x = [int(v) for v in np.random.default_rng(1).integers(-(1 << 24), 1 << 24, 64)]
    dense = M.hb_cascade(x, coefs)
    y = resample(x, 44100.0, 44100.0, coefs)
    ok = all(y[k] == dense[2 + 16 * k] for k in range(len(y)))
    print('identity 44.1k->44.1k (R = 16.0, mu = 0): y[k] == d[2+16k] for all %d outputs: %s'
          % (len(y), 'OK' if ok else 'FAIL'))
    # 2) ramp through Lagrange window: mu = 0.5 between two nodes
    d = [(i - 2) << 12 for i in range(6)]
    print('lagrange window check (nodes -2..3, mu=0.5): %d (expect 2048)' % M.lagrange(d, 1 << 23, fq))
    # 3) spectral: whole chain
    for fs_in, fs_out in ((44100.0, 44100.0 * (1 + 100e-6)), (48000.0, 44100.0), (44100.0, 48000.0)):
        for f0 in (1000.0, 19000.0):
            N = 6000
            n = np.arange(N)
            x = np.round(0.5 * (1 << 25) * np.sin(2 * np.pi * f0 * n / fs_in)).astype(np.int64)
            yy = resample([int(v) for v in x], fs_in, fs_out, coefs)
            seg = yy[1500:1500 + 4096]           # skip cascade group delay
            s, r, c = sinad(seg, f0, fs_out)
            amp = np.hypot(c[0], c[1]) / (0.5 * (1 << 25))
            w = np.blackman(len(r))
            R = np.abs(np.fft.rfft(r * w)); S = np.abs(np.fft.rfft(seg * w))
            sfdr = 20 * np.log10(R.max() / S.max())
            print('%5.1fk -> %8.3fk, %5.0f Hz: SINAD %6.1f dB, worst spur %6.1f dBc, gain %+.4f dB'
                  % (fs_in / 1e3, fs_out / 1e3, f0, s, sfdr, 20 * np.log10(amp)))


def golden(out_dir):
    os.makedirs(out_dir, exist_ok=True)
    rng = np.random.default_rng(7)
    n = np.arange(400)
    x = np.round(0.7 * (1 << 25) * np.sin(2 * np.pi * 997 * n / 48000.0)
                 + rng.integers(-(1 << 20), 1 << 20, len(n))).astype(np.int64)
    tr = []
    resample([int(v) for v in x], 48000.0, 44100.0, trace=tr)
    with open(os.path.join(out_dir, 'resample_x.txt'), 'w') as f:
        f.write('\n'.join(str(int(v)) for v in x) + '\n')
    with open(os.path.join(out_dir, 'resample_trace.txt'), 'w') as f:
        f.write('# n mu d0 d1 d2 d3 d4 d5 y   (48k -> 44.1k, R = %d, FRAC = %d, phi0 = 2<<FRAC)\n'
                % (int(round(16 * 48000.0 / 44100.0 * (1 << FRAC))), FRAC))
        for (_, nn, mu, win, v) in tr:
            f.write('%d %d %s %d\n' % (nn, mu, ' '.join(str(int(q)) for q in win), v))
    print('golden: %d inputs, %d outputs -> %s' % (len(x), len(tr), out_dir))


if __name__ == '__main__':
    selftest()
    if '--golden' in sys.argv:
        golden(sys.argv[sys.argv.index('--golden') + 1])
