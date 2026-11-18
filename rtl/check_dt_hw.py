# Verify the dt_dbg hardware dump (k window at CAP_OFF) against dt_model's k sequence.
import sys, zipfile
import numpy as np

sr = sys.argv[1]
RTL = r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl'
CAP_OFF = 8192
N_CAP = 256
FS = 25e6
BT = FS / 1e6                 # 1 Mbaud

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
print('capture %.1f ms, min run %d samples' % (n / FS * 1e3, runs.min()))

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
print('frames=%d errors=%d' % (len(frames), sum(1 for f in frames if not f[2])))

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

k = [int(v) for v in open(RTL + r'\k_out_exp.txt').read().split()]
exp = ''.join('%02X' % (v & 0xFF) for v in k[CAP_OFF:CAP_OFF + N_CAP])
ok = True
for i, l in enumerate(lines):
    if len(l) != 2 * N_CAP:
        print('  line %d: bad length %d' % (i, len(l))); ok = False; continue
    bad = sum(1 for j in range(0, len(l), 2) if l[j:j+2] != exp[j:j+2])
    print('  line %d: %d bytes, mismatching %d' % (i, len(l) // 2, bad))
    if bad: ok = False
print('expected[0:16]:', exp[:16])
if lines: print('got     [0:16]:', lines[0][:16])
print('RESULT:', 'PASS - hardware chain window bit-exact' if ok and lines else 'FAIL')
sys.exit(0 if ok and lines else 1)
