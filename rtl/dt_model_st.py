# Stereo golden model for dt_chain (Q1.25 interp, shared MAC is transparent):
# L and R are independent through the same arithmetic.
import numpy as np

RTL = r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl'
FS = 44100.0
CMAX = (1 << 25) - 1
XMAX = (1 << 28) - 1
GAIN = 105513   # 0.805 in Q1.17 (fade_muten GAIN_NOM, AK4499EX 0 dBr)
coeffs = [[int(v) for v in l.split()] for l in open(RTL + r'\interp_coeffs.txt').read().splitlines() if l.strip()]


def sat(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def cascade(xin):
    acc = np.asarray(xin, dtype=np.int64)
    for c in coeffs:
        L = len(acc)
        xp = np.r_[np.zeros(len(c), dtype=np.int64), acc]
        even = np.zeros(L, dtype=np.int64)
        for j, cc in enumerate(c):
            if cc:
                even += cc * xp[len(c) + np.arange(L) - j]
        even = (even + (1 << 16)) >> 17
        even = np.clip(even, -CMAX - 1, CMAX)
        odd = xp[len(c) + np.arange(L) - (len(c) // 2 - 1)]
        out = np.empty(2 * L, dtype=np.int64)
        out[0::2] = even
        out[1::2] = odd
        acc = out
    return acc


B1 = [-16384, -32765, -32760]; B2 = [0, 16384, 16384]
A1 = [-13923, -30803, -28605]; A2 = [0, 14828, 12601]
FS_, FC_, KMAX, CLAMP = 22, 14, 63, 2 << 22
hc, hs = 1 << (FC_ - 1), 1 << (FS_ - 1)


def sdm(xs):
    s1 = [0, 0, 0]; s2 = [0, 0, 0]; out = np.empty(len(xs), dtype=np.int64)
    for n, x in enumerate(xs):
        f = sum(s1); y = int(x) + f
        k = max(-KMAX, min(KMAX, (y + hs) >> FS_))
        v = k << FS_; e = v - y
        out[n] = k
        u = e
        for i in range(3):
            o = u + s1[i]
            s1n = ((B1[i] * u + hc) >> FC_) - ((A1[i] * o + hc) >> FC_) + s2[i]
            s2n = ((B2[i] * u + hc) >> FC_) - ((A2[i] * o + hc) >> FC_)
            s1[i] = max(-CLAMP, min(CLAMP, s1n)); s2[i] = max(-CLAMP, min(CLAMP, s2n))
            u = o
    return out


def chain(pcm, gain=GAIN):
    g = np.array([sat(((int(x) << 2) * gain + (1 << 16)) >> 17, -CMAX - 1, CMAX) for x in pcm], dtype=np.int64)
    y = cascade(g)
    xm = np.array([sat(((int(v) * 63 + 4) >> 3), -XMAX - 1, XMAX) for v in y], dtype=np.int64)
    return sdm(xm)


# The demo below used to run at import time, writing pcm_l/r and k_l/r_exp. That made the
# module unusable as a library (any importer regenerated the regression vectors). Keep the
# behaviour when run as a script, but not on import.
if __name__ == '__main__':
    N = 256
    t = np.arange(N)
    pcm_l = np.round(10 ** (-1 / 20) * 8388607.0 * np.sin(2 * np.pi * 997.0 * t / FS + 0.2)).astype(np.int64)
    pcm_r = np.round(0.794 * 8388607.0 * np.sin(2 * np.pi * 1234.0 * t / FS + 1.1)).astype(np.int64)

    kl = chain(pcm_l)
    kr = chain(pcm_r)
    open(RTL + r'\pcm_l.txt', 'w', encoding='ascii', newline='\n').write('\n'.join(str(int(v)) for v in pcm_l) + '\n')
    open(RTL + r'\pcm_r.txt', 'w', encoding='ascii', newline='\n').write('\n'.join(str(int(v)) for v in pcm_r) + '\n')
    open(RTL + r'\k_l_exp.txt', 'w', encoding='ascii', newline='\n').write('\n'.join(str(int(v)) for v in kl) + '\n')
    open(RTL + r'\k_r_exp.txt', 'w', encoding='ascii', newline='\n').write('\n'.join(str(int(v)) for v in kr) + '\n')
    print('L k range %d..%d, R k range %d..%d, outputs %d each'
          % (kl.min(), kl.max(), kr.min(), kr.max(), len(kl)))
