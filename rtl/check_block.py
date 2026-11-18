# Verify the deterministic per-block k-dump (core reset, input ROM[0..255]) against the model.
# Usage: python check_block.py capture.sr
import sys, json, zipfile
import numpy as np

sr = sys.argv[1]
FS = 25e6
BT = FS / 1e6          # 1 Mbaud -> 25 samples/bit
with zipfile.ZipFile(sr) as z:
    data = np.concatenate([np.frombuffer(z.read(e.filename), dtype='<u2')
                           for e in z.infolist() if e.filename.startswith('logic-1-')])
bits = ((data >> 6) & 1).astype(np.uint8)
n = len(bits)
d = np.diff(bits.astype(np.int8))
st = np.r_[0, np.flatnonzero(d != 0) + 1]
en = np.r_[np.flatnonzero(d != 0) + 1, n]
vl = bits[st]
runs = en - st

start_from = 0
for k in range(len(st)):
    if vl[k] == 1 and runs[k] >= 20 * BT:
        start_from = int(en[k]); break

fall = [int(st[k]) for k in range(1, len(st)) if vl[k] == 0 and vl[k-1] == 1 and st[k] >= start_from]
frames, idx = [], 0
while idx < len(fall):
    s = fall[idx]
    if s + int(round(BT * 9.5)) >= n: break
    b = 0
    for k in range(8):
        p = s + int(round(BT * (1.5 + k)))
        b |= (int(bits[p]) if p < n else 1) << k
    sp = s + int(round(BT * 9.5))
    frames.append((s, b, (int(bits[sp]) if sp < n else 1) == 1))
    idx += 1
    while idx < len(fall) and fall[idx] < s + int(BT * 9.2): idx += 1
print('capture %.1f ms | frames=%d errors=%d' % (n / FS * 1e3, len(frames), sum(1 for f in frames if not f[2])))

lines, cur = [], []
for s, b, ok in frames:
    if b == 0x0A:
        lines.append(''.join(cur)); cur = []
    elif (0x30 <= b <= 0x39) or (0x41 <= b <= 0x46):
        cur.append(chr(b))
    else:
        cur = []
if len(cur) >= 2: lines.append(''.join(cur))
lines = [l for l in lines if len(l) >= 2]
print('lines:', [len(l) for l in lines])

# model: zero states, input ROM[0..255]
ROM = json.load(open(r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\sine_rom_ref.json'))
B1 = [-16384, -32765, -32760]; B2 = [0, 16384, 16384]
A1 = [-13923, -30803, -28605]; A2 = [0, 14828, 12601]
FS_, FC_, KMAX, CLAMP = 22, 14, 63, 2 << 22
hc, hs = 1 << (FC_ - 1), 1 << (FS_ - 1)
s1 = [0, 0, 0]; s2 = [0, 0, 0]; km = []
for m in range(256):
    x = ((ROM[(4 * m) % 1024] << 6) * 63) >> 1
    f = sum(s1); y = x + f
    kk = max(-KMAX, min(KMAX, (y + hs) >> FS_))
    vv = kk << FS_; e = vv - y
    km.append(kk)
    u = e
    for i in range(3):
        o = u + s1[i]
        s1n = ((B1[i]*u + hc) >> FC_) - ((A1[i]*o + hc) >> FC_) + s2[i]
        s2n = ((B2[i]*u + hc) >> FC_) - ((A2[i]*o + hc) >> FC_)
        s1[i] = max(-CLAMP, min(CLAMP, s1n)); s2[i] = max(-CLAMP, min(CLAMP, s2n))
        u = o
exp = ''.join('%02X' % (v & 0xFF) for v in km)
print('model first 32 chars:', exp[:32])

ok = bool(lines)
for li, h in enumerate(lines):
    h = h[:len(h) & ~1]
    hh = h[:len(exp)] if len(h) > len(exp) else h
    bad = [i for i in range(0, len(hh), 2) if hh[i:i+2] != exp[i:i+2]]
    print('  line %d: %d chars, mismatching bytes=%d %s' % (li, len(h), len(bad) // 2, bad[:8]))
    if bad: ok = False
print('RESULT:', 'PASS - per-block k sequence bit-exact' if ok else 'FAIL')
sys.exit(0 if ok else 1)
