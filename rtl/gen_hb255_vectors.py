"""T29 vectors: exact event-level model of asrc_hb255 + test input.

Reads asrc/hb255_coef.v, writes hb255_in.txt / hb255_exp.txt in rtl/.
Model: every 2nd input of a channel triggers one job anchored at the address of
that sample; window x[p-2k] + x[p-254+2k] (mod 256), centre x[p-127]; the RTL's
exact arithmetic (split products are exact, so plain integers suffice).
"""
import re
import numpy as np

here = r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl'

txt = open(here + r'\asrc\hb255_coef.v', encoding='utf-8').read()
c = [(-1 if s else 1) * int(v) for s, v in re.findall(r"6'd\d+: c = (-?)27'sd(\d+);", txt)]
assert len(c) == 64, len(c)

FS_MOD = 112896000.0
FS_IN = 88200.0
NS = 1200                                   # inputs, both channels
K = 64

# tone 997 Hz + deterministic PRBS-like dither, amplitude well below saturation
rng = np.random.default_rng(12345)
x = (np.round(2**22 * np.sin(2 * np.pi * 997.0 * np.arange(NS) / FS_IN))
     + rng.integers(-2**12, 2**12, NS)).astype(np.int64)

ring = {0: [0] * 256, 1: [0] * 256}
wp = {0: 0, 1: 0}
cnt = {0: 0, 1: 0}
outs = []
for i in range(NS):
    ch = i & 1
    ring[ch][wp[ch]] = int(x[i])
    p = wp[ch]
    wp[ch] = (wp[ch] + 1) & 255
    ev = (cnt[ch] == 1)
    cnt[ch] ^= 1
    if ev:
        acc = 0
        for k in range(K):
            acc += c[k] * (ring[ch][(p - 2 * k) & 255] + ring[ch][(p - 254 + 2 * k) & 255])
        acc += ring[ch][(p - 127) & 255] << 26
        y = (acc + (1 << 26)) >> 27
        y = 33554431 if y > 33554431 else (-33554432 if y < -33554432 else y)
        outs.append((ch, y))

with open(here + r'\hb255_in.txt', 'w', encoding='ascii', newline='\n') as f:
    for i in range(NS):
        f.write('%d %d\n' % (i & 1, x[i]))
with open(here + r'\hb255_exp.txt', 'w', encoding='ascii', newline='\n') as f:
    for ch, y in outs:
        f.write('%d %d\n' % (ch, y))
print('vectors: in=%d exp=%d (jobs=%d)' % (NS, len(outs), len(outs)))
