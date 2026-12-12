# ============================================================================
#  dt_model.py — golden model of dt_chain: PCM -> gain 0.805 -> interp x128 -> SDM
#  Bit-exact with dt_chain.v (Q1.27 interp, Q1.17 gain/coeffs, modulator LSB units).
#  Writes pcm_in.txt (24-bit PCM) and k_out_exp.txt (7-bit codes).
# ============================================================================
import numpy as np

RTL = r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl'
FS = 44100.0
CMAX = (1 << 25) - 1          # Q1.25 signed 26-bit
XMAX = (1 << 28) - 1          # modulator units signed 29-bit
GAIN = 105513                 # 0.805 in Q1.17 (fade_muten GAIN_NOM, AK4499EX 0 dBr)

coeffs = [[int(v) for v in line.split()] for line in open(RTL + r'\interp_coeffs.txt').read().splitlines() if line.strip()]


def sat(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def sat28(v):
    return sat(v, -CMAX - 1, CMAX)


def sat29(v):
    return sat(v, -XMAX - 1, XMAX)


def cascade_fixed(xin):
    acc = np.asarray(xin, dtype=np.int64)
    out_stages = []
    for c in coeffs:
        L = len(acc)
        Lc = len(c)
        xp = np.r_[np.zeros(Lc, dtype=np.int64), acc]
        even = np.zeros(L, dtype=np.int64)
        for j, cc in enumerate(c):
            if cc:
                even += cc * xp[Lc + np.arange(L) - j]
        even = (even + (1 << 16)) >> 17
        even = np.clip(even, -CMAX - 1, CMAX)
        odd = xp[Lc + np.arange(L) - (Lc // 2 - 1)]
        out = np.empty(2 * L, dtype=np.int64)
        out[0::2] = even
        out[1::2] = odd
        acc = out
        out_stages.append(acc.copy())
    return out_stages


# ---- modulator model (same as sdm_core) ----
B1 = [-16384, -32765, -32760]; B2 = [0, 16384, 16384]
A1 = [-13923, -30803, -28605]; A2 = [0, 14828, 12601]
FS_, FC_, KMAX, CLAMP = 22, 14, 63, 2 << 22
hc, hs = 1 << (FC_ - 1), 1 << (FS_ - 1)


def sdm(xs):
    s1 = [0, 0, 0]; s2 = [0, 0, 0]; out = []
    for x in xs:
        f = sum(s1); y = int(x) + f
        k = max(-KMAX, min(KMAX, (y + hs) >> FS_))
        v = k << FS_; e = v - y
        out.append(k)
        u = e
        for i in range(3):
            o = u + s1[i]
            s1n = ((B1[i] * u + hc) >> FC_) - ((A1[i] * o + hc) >> FC_) + s2[i]
            s2n = ((B2[i] * u + hc) >> FC_) - ((A2[i] * o + hc) >> FC_)
            s1[i] = max(-CLAMP, min(CLAMP, s1n)); s2[i] = max(-CLAMP, min(CLAMP, s2n))
            u = o
    return np.array(out, dtype=np.int64)


N = 256
amp = 10 ** (-1 / 20)                     # -1 dBFS
t = np.arange(N)
pcm = np.round(amp * 8388607.0 * np.sin(2 * np.pi * 997.0 * t / FS + 0.2)).astype(np.int64)

g = np.array([sat28(((int(x) << 2) * GAIN + (1 << 16)) >> 17) for x in pcm], dtype=np.int64)
stg = cascade_fixed(g)
y6 = stg[-1]
xm = np.array([sat29(((int(y) * 63 + 4) >> 3)) for y in y6], dtype=np.int64)
k = sdm(xm)

open(RTL + r'\pcm_in.txt', 'w', encoding='ascii', newline='\n').write('\n'.join(str(int(v)) for v in pcm) + '\n')
open(RTL + r'\k_out_exp.txt', 'w', encoding='ascii', newline='\n').write('\n'.join(str(int(v)) for v in k) + '\n')
print('pcm: %d samples, %.2f dBFS peak; interp out %d; k range %d..%d'
      % (N, 20 * np.log10(np.max(np.abs(pcm)) / 8388608.0), len(k), k.min(), k.max()))
print('max |x_int| = %d (%.2f LSB), gain peak %.3f' % (np.max(np.abs(xm)), np.max(np.abs(xm)) / 2 ** 22,
                                                       np.max(np.abs(g)) / 2 ** 25))
print('wrote pcm_in.txt and k_out_exp.txt')
