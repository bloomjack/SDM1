# Phase-1 system acceptance: all 8 J3 debug pins captured simultaneously.
# Wiring (SLogic channel -> J3 pin -> RTL signal):
#   D0 -> J3.6 -> LRCK dup        D4 -> J3.4 -> sample_reg[23] (sine sign)
#   D1 -> J3.7 -> LOCK dup        D5 -> J3.5 -> LOCK
#   D2 -> J3.8 -> const HIGH      D6 -> J3.2 -> uart_dump_tx
#   D3 -> J3.1 -> BCK             D7 -> J3.3 -> LRCK
# Usage: python verify_system_pins.py [capture.sr]
import sys, zipfile
import numpy as np

sr = sys.argv[1] if len(sys.argv) > 1 else r'C:\Users\HOME\AppData\Local\Temp\kilo\sys8.sr'
FS = 25e6
BT = FS / 23041.5

with zipfile.ZipFile(sr) as z:
    data = np.concatenate([np.frombuffer(z.read(e.filename), dtype='<u2')
                           for e in z.infolist() if e.filename.startswith('logic-1-')])
n = len(data)
dur = n / FS
B = {i: ((data >> i) & 1).astype(np.uint8) for i in range(8)}


def freq(b):
    e = np.count_nonzero(np.diff(b.astype(np.int8)) == 1)
    return e / dur


def duty(b):
    return b.sum() / len(b)


def edges(b):
    d = np.diff(b.astype(np.int8))
    return np.flatnonzero(d == 1) + 1, np.flatnonzero(d == -1) + 1


print('capture: %s | %d samples = %.3f ms @ %.1f MSps' % (sr, n, dur * 1e3, FS / 1e6))
print('%-3s %-6s %-14s %-10s %s' % ('ch', 'J3', 'signal', 'frequency', 'high'))
names = {0: ('6', 'LRCK dup'), 1: ('7', 'LOCK dup'), 2: ('8', 'const HIGH'),
         3: ('1', 'BCK'), 4: ('4', 'sine MSB/sign'), 5: ('5', 'LOCK'),
         6: ('2', 'uart_dump_tx'), 7: ('3', 'LRCK')}
for i in range(8):
    print('D%d  %-6s %-14s %-10s %.4f' % (i, names[i][0], names[i][1],
                                          ('%.3f kHz' % (freq(B[i]) / 1e3)) if freq(B[i]) else 'DC',
                                          duty(B[i])))

f_lrck, f_bck = freq(B[0]), freq(B[3])
ok = {}
ok['BCK 3.124944 MHz'] = abs(f_bck - 100e6 / 32) / (100e6 / 32) < 2e-3
ok['BCK = 32 x LRCK'] = abs(f_bck / f_lrck - 32) < 0.01
ok['LRCK 97.656 kHz'] = abs(f_lrck - 97656.25) / 97656.25 < 2e-3
ok['LRCK duty 0.5'] = abs(duty(B[0]) - 0.5) < 0.01
# same net on two pins: edges must coincide within one capture sample (LA channel skew)
e0r, _ = edges(B[0])
e7r, _ = edges(B[7])
dup_ok = len(e0r) == len(e7r) and bool(np.all(np.abs(e0r - e7r) <= 1))
ok['LRCK dup (D7) same net (+-1 sample)'] = dup_ok
ok['LOCK D5 = 1'] = bool(B[5].all())
ok['LOCK D1 = 1'] = bool(B[1].all())
ok['const HIGH D2 = 1'] = bool(B[2].all())
ok['sine sign freq 24.414 kHz'] = abs(freq(B[4]) - f_lrck / 4) / (f_lrck / 4) < 0.02
ok['sine sign duty 0.25'] = abs(duty(B[4]) - 0.25) < 0.03

# LRCK edge aligned to BCK falling edge (I2S): all LRCK transitions coincide with a BCK edge
r_b, f_b = edges(B[3])
r_l, f_l = edges(B[0])


def nearest(arr, x):
    k = np.searchsorted(arr, x)
    c = []
    if k < len(arr): c.append(arr[k] - x)
    if k > 0: c.append(x - arr[k - 1])
    return min(c)
dist = max(nearest(f_b, x) for x in f_l)
ok['LRCK edges aligned to BCK (%d samples max)' % dist] = dist <= 2

# UART dump decode on D6
bits = B[6]
d = np.diff(bits.astype(np.int8))
st = np.r_[0, np.flatnonzero(d != 0) + 1]
en = np.r_[np.flatnonzero(d != 0) + 1, n]
vl = bits[st]
# A capture can start in the middle of a packet; drop that partial packet by starting at the
# end of the first long idle run (a real inter-packet pause is ~17 bit times).
start_from = 0
for k in range(len(st)):
    if vl[k] == 1 and en[k] - st[k] >= 20 * BT:
        start_from = int(en[k])
        break
print('UART decode starts at %.3f ms (after first >=20 bit idle); %d runs skipped'
      % (start_from / FS * 1e3, int(np.searchsorted(st, start_from))))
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
    stop = int(bits[s + int(round(BT * 9.5))]) if s + int(round(BT * 9.5)) < n else 1
    frames.append((s, b, stop == 1))
    idx += 1
    while idx < len(fall) and fall[idx] < s + int(BT * 9.2):
        idx += 1

lines, cur, line_start = [], '', None
for s, b, stop in frames:
    if not stop:
        cur, line_start = '', None
        continue
    if b == 0x0A:
        lines.append((cur, line_start))
        cur, line_start = '', None
    elif 32 <= b < 127:
        if not cur:
            line_start = s
        cur += chr(b)
    else:
        cur, line_start = '', None

words, sign_ok, sign_n = [], 0, 0
print('\nUART: %d frames, %d framing errors, %d LF-terminated lines'
      % (len(frames), sum(1 for f in frames if not f[2]), len(lines)))
for txt, s in lines:
    tag = ''
    if len(txt) == 6 and all(c in '0123456789ABCDEF' for c in txt):
        words.append((txt, s))
        w = int(txt, 16)
        sign_n += 1
        eq = int(B[4][s] == ((w >> 23) & 1))
        sign_ok += eq
        tag = 'sign pin=%d bit23=%d %s' % (B[4][s], (w >> 23) & 1, 'ok' if eq else 'MISMATCH')
    print('  %-8s @ %.3f ms  %s' % (txt, s / FS * 1e3 if s is not None else -1, tag))
EXPECT = {'000000', '7FFFC0', '800040'}
ok['UART words in expected set'] = all(w in EXPECT for w, _ in words) and len(words) > 0
ok['UART 0 framing errors'] = not any(not f[2] for f in frames)
ok['word sign == sine-MSB pin'] = sign_n > 0 and sign_ok == sign_n
ok['all three words seen'] = EXPECT.issubset({w for w, _ in words})

print('\nchecks:')
for k, v in ok.items():
    print('  [%s] %s' % ('PASS' if v else 'FAIL', k))
print('\nRESULT: %s' % ('PASS - full 8-channel phase-1 acceptance' if all(ok.values()) else 'FAIL'))
sys.exit(0 if all(ok.values()) else 1)
