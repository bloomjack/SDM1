# Decode the phase-2 UART k-dump from a sigrok capture and verify it bit-exactly
# against the Python golden model driven by the RTL NCO sequence.
#
# UART: 8N1 @ 1 Mbaud (25 clocks/bit at 25 MHz), sampled by the LA at 25 MSps
#       -> BT = 25 capture samples. Data on D6 (J3.2). Line = 512 hex chars (256 k values) + LF.
# Model input: s[n] = ROM[(2n) mod 1024], x_int = ((s<<6)*63) >> 1  (same as sdm_dbg.v).
# Usage: python decode_kdump.py capture.sr [--bit 6] [--fs 25e6] [--baud 1e6]
import argparse, json, re, sys, zipfile
import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument('sr')
ap.add_argument('--bit', type=int, default=6)
ap.add_argument('--fs', type=float, default=25e6)
ap.add_argument('--baud', type=float, default=1e6)
ap.add_argument('--rom', default=r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\sine_rom_ref.json')
a = ap.parse_args()

BT = a.fs / a.baud
with zipfile.ZipFile(a.sr) as z:
    data = np.concatenate([np.frombuffer(z.read(e.filename), dtype='<u2')
                           for e in z.infolist() if e.filename.startswith('logic-1-')])
bits = ((data >> a.bit) & 1).astype(np.uint8)
n = len(bits)

d = np.diff(bits.astype(np.int8))
st = np.r_[0, np.flatnonzero(d != 0) + 1]
en = np.r_[np.flatnonzero(d != 0) + 1, n]
vl = bits[st]
runs = en - st
print('capture: %d samples = %.3f ms @ %.4f MSps, bit %d' % (n, n / a.fs * 1e3, a.fs / 1e6, a.bit))
print('BT = %.3f samples; min run = %d' % (BT, runs.min()))

start_from = 0
for k in range(len(st)):
    if vl[k] == 1 and runs[k] >= 20 * BT:
        start_from = int(en[k])
        break

fall = [int(st[k]) for k in range(1, len(st)) if vl[k] == 0 and vl[k - 1] == 1 and st[k] >= start_from]
frames, idx = [], 0
while idx < len(fall):
    s = fall[idx]
    if s + int(round(BT * 9.5)) >= n:
        break
    b = 0
    for k in range(8):
        p = s + int(round(BT * (1.5 + k)))
        b |= (int(bits[p]) if p < n else 1) << k
    sp = s + int(round(BT * 9.5))
    stop = int(bits[sp]) if sp < n else 1
    frames.append((s, b, stop == 1))
    idx += 1
    while idx < len(fall) and fall[idx] < s + int(BT * 9.2):
        idx += 1

ferr = [f for f in frames if not f[2]]
print('frames=%d framing_errors=%d' % (len(frames), len(ferr)))

lines, cur = [], []
for s, b, ok in frames:
    if b == 0x0A:
        lines.append(cur)
        cur = []
    elif (0x30 <= b <= 0x39) or (0x41 <= b <= 0x46):
        cur.append(chr(b))
    else:
        cur = []
if len(cur) >= 2:
    lines.append(cur)

lines = [''.join(l) for l in lines if len(l) >= 2]
print('lines: %s' % [len(l) for l in lines])

# ---- Python golden model on the same NCO sequence ----
ROM = json.load(open(a.rom))
B1 = [-16384, -32765, -32760]; B2 = [0, 16384, 16384]
A1 = [-13923, -30803, -28605]; A2 = [0, 14828, 12601]
FS_, FC_, KMAX, CLAMP = 22, 14, 63, 2 << 22
hc, hs = 1 << (FC_ - 1), 1 << (FS_ - 1)
NN = 4000
x = [(((ROM[(2 * m) % 1024] << 6) * 63) >> 1) for m in range(NN)]
s1 = [0, 0, 0]; s2 = [0, 0, 0]; km = []
for m in range(NN):
    f = sum(s1); y = x[m] + f
    kk = max(-KMAX, min(KMAX, (y + hs) >> FS_))
    v = kk << FS_; e = v - y
    km.append(kk)
    u = e
    for i in range(3):
        o = u + s1[i]
        s1n = ((B1[i] * u + hc) >> FC_) - ((A1[i] * o + hc) >> FC_) + s2[i]
        s2n = ((B2[i] * u + hc) >> FC_) - ((A2[i] * o + hc) >> FC_)
        s1[i] = max(-CLAMP, min(CLAMP, s1n))
        s2[i] = max(-CLAMP, min(CLAMP, s2n))
        u = o

ok = bool(lines)
for li, h in enumerate(lines):
    h = h[:len(h) & ~1]
    vals = [int(h[i:i+2], 16) for i in range(0, len(h), 2)]
    vals = [v - 256 if v >= 128 else v for v in vals]
    hits = [o for o in range(NN - len(vals)) if km[o:o + len(vals)] == vals]
    print('  line %d: %d samples, offsets %s' % (li, len(vals), hits[:4]))
    if not hits:
        ok = False
        print('    decoded[0:16]:', vals[:16])

print('RESULT:', 'PASS - hardware k-dump is bit-exact vs golden model' if ok else 'FAIL')
sys.exit(0 if ok else 1)
