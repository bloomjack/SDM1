# Verify the stereo dt_dbg dump: line = 512 L hex chars + 512 R hex chars.
import sys, zipfile
import numpy as np

sr = sys.argv[1]
BAUD = float(sys.argv[2]) if len(sys.argv) > 2 else 1e6
RTL = r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl'
CAP_OFF, N_CAP = 8192, 256
FS = 25e6
BT = FS / BAUD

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
print('capture %.1f ms' % (n / FS * 1e3))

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
lines = [l for l in lines if len(l) > 0]
print('line lengths:', [len(l) for l in lines])

kl = [int(v) for v in open(RTL + r'\k_l_exp.txt').read().split()]
kr = [int(v) for v in open(RTL + r'\k_r_exp.txt').read().split()]
exp_l = ''.join('%02X' % (v & 0xFF) for v in kl[CAP_OFF:CAP_OFF + N_CAP])
exp_r = ''.join('%02X' % (v & 0xFF) for v in kr[CAP_OFF:CAP_OFF + N_CAP])

ok = bool(lines)
for i, l in enumerate(lines):
    if len(l) != 2 * 2 * N_CAP:
        print('  line %d: bad length %d (want %d)' % (i, len(l), 4 * N_CAP)); ok = False; continue
    hl, hr = l[:2 * N_CAP], l[2 * N_CAP:]
    bl = sum(1 for j in range(0, len(hl), 2) if hl[j:j+2] != exp_l[j:j+2])
    br = sum(1 for j in range(0, len(hr), 2) if hr[j:j+2] != exp_r[j:j+2])
    print('  line %d: L mismatches=%d, R mismatches=%d' % (i, bl, br))
    if bl or br: ok = False
print('expected L[0:8]:', exp_l[:8], ' R[0:8]:', exp_r[:8])
if lines and len(lines[0]) >= 16: print('got      L[0:8]:', lines[0][:8], ' R[0:8]:', lines[0][2*N_CAP:2*N_CAP+8])
print('RESULT:', 'PASS - stereo hardware chain bit-exact' if ok else 'FAIL')
sys.exit(0 if ok else 1)
