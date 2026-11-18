# Phase-1 UART dump decoder + bit-exact verification (SDM debug build, rev B).
#
# Input:  sigrok .sr capture (SLogic16U3) of the uart_dump_tx pin (J3.2 -> D6),
#         capture channel bit 6, 8N1 @ 23041.5 baud.
# Method: extract raw bit plane for one channel, frame on 1->0 (idle->start) edges,
#         sample data bits at bit centres (LSB first), check stop bit, then resume
#         scanning at the END of the stop bit (s + 9.2*BT) so the next start bit is
#         never skipped (this was the bug in the first version: it resumed at the
#         start bit itself and lost the 1->0 edge).
# Output: decoded ASCII lines, per-frame framing errors, PASS/FAIL vs the expected
#         dump words of the +/-max/zero sine samples.
#
# Usage: python decode_uart_dump.py [capture.sr] [--bit 6] [--fs 25e6] [--baud 23041.5]
# No external tools required (reads the .sr zip directly; logic-1-* is <u2 LE, unitsize=2).
import argparse, re, sys, zipfile
import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument('sr', nargs='?', default=r'C:\Users\HOME\AppData\Local\Temp\kilo\revB3.sr')
ap.add_argument('--bit', type=int, default=6, help='channel bit inside the logic-1-* sample word')
ap.add_argument('--fs', type=float, default=25e6, help='capture samplerate, Hz')
ap.add_argument('--baud', type=float, default=23041.5, help='UART baud rate')
ap.add_argument('--expect', default='000000,7FFFC0,800040', help='comma-separated expected words')
a = ap.parse_args()

BT = a.fs / a.baud
EXPECT = {w.strip().upper() for w in a.expect.split(',') if w.strip()}

with zipfile.ZipFile(a.sr) as z:
    meta = z.read('metadata').decode('utf-8', 'replace') if 'metadata' in z.namelist() else ''
    chunks = [np.frombuffer(z.read(e.filename), dtype='<u2')
              for e in z.infolist() if e.filename.startswith('logic-1-')]
data = np.concatenate(chunks)
bits = ((data >> a.bit) & 1).astype(np.uint8)
n = len(bits)

d = np.diff(bits.astype(np.int8))
edges = np.flatnonzero(d != 0) + 1
starts = np.r_[0, edges]
ends = np.r_[edges, n]
vals = bits[starts]
runs = ends - starts

print('capture: %d samples = %.3f ms @ %.4f MSps, channel bit %d'
      % (n, n / a.fs * 1e3, a.fs / 1e6, a.bit))
print('baud %.2f -> BT = %.3f samples (min run = %d)' % (a.baud, BT, runs.min()))

fall = [int(starts[k]) for k in range(1, len(runs)) if vals[k] == 0 and vals[k - 1] == 1]


def bit_at(p):
    return int(bits[p]) if 0 <= p < n else 1


frames = []          # (start_sample, byte, framing_ok)
idx = 0
while idx < len(fall):
    s = fall[idx]
    if s + int(round(BT * 9.5)) >= n:
        break
    b = 0
    for k in range(8):
        b |= bit_at(s + int(round(BT * (1.5 + k)))) << k
    ok = bit_at(s) == 0 and bit_at(s + int(round(BT * 9.5))) == 1
    frames.append((s, b, ok))
    idx += 1
    nxt = s + int(BT * 9.2)                     # end of this stop bit
    while idx < len(fall) and fall[idx] < nxt:
        idx += 1

ferr = [f for f in frames if not f[2]]
print('candidate falling edges: %d | frames: %d | framing errors: %d'
      % (len(fall), len(frames), len(ferr)))
print('first frame @ %.3f ms, last @ %.3f ms'
      % (frames[0][0] / a.fs * 1e3, frames[-1][0] / a.fs * 1e3))

st = np.array([f[0] for f in frames])
gaps = np.diff(st)
pk = [st[0]] + [st[k + 1] for k in range(len(gaps)) if gaps[k] > 25000]
print('packet starts (ms): %s | inter-frame gap = %s bit times'
      % ([round(x / a.fs * 1e3, 3) for x in pk],
         sorted(set(round(g / BT, 2) for g in gaps[gaps <= 25000]))))

lines, cur, cur_e = [], '', 0
for s, b, ok in frames:
    cur_e += 0 if ok else 1
    if b == 0x0A:
        lines.append((cur, cur_e)); cur, cur_e = '', 0
    elif 32 <= b < 127:
        cur += chr(b)
    else:
        cur += '\\x%02X' % b
if cur:
    lines.append((cur, cur_e))

print('\ndecoded lines (%d):' % len(lines))
for t, e in lines:
    print('  %-8s frame_errors=%d' % (t, e))

words = [t for t, _ in lines]
all_hex6 = all(re.fullmatch(r'[0-9A-F]{6}', w) for w in words)
bad = [w for w in words if w not in EXPECT]
covered = EXPECT.issubset(set(words))
print('\nwords: %s' % words)
print('all 6-char hex: %s | all in expected set: %s | all expected present: %s | framing errors: %d'
      % (all_hex6, not bad, covered, len(ferr) + sum(e for _, e in lines)))

ok = all_hex6 and not bad and covered and not ferr
print('\nRESULT: %s' % ('PASS - bit-exact UART dump confirmed' if ok else 'FAIL'))
sys.exit(0 if ok else 1)
