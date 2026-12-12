# Decode the 40-bit status frame (J3.6/7/8 -> D0/D1/D2) and print the MUTE/fade
# timeline: every change of stream_ok / kill / fade / muten / gain flags with its
# time and the delta from the previous change. Resolution = one frame per fs tick
# (22.68 us at 44.1 kHz).
import sys
import zipfile

import numpy as np

DATA_CH, SCLK_CH, FRM_CH = 0, 1, 2
FADE = {0: "MUTED", 1: "UNMUTE", 2: "FADEIN", 3: "IDLE", 4: "FADEOUT", 5: "FLUSH"}

p = sys.argv[1]
z = zipfile.ZipFile(p)
parts = sorted([n for n in z.namelist() if n.startswith("logic-1-")],
               key=lambda n: int(n.rsplit("-", 1)[1]))
w = np.frombuffer(b"".join(z.read(n) for n in parts), dtype="<u2").astype(np.uint32)
sr = 25e6


def b(ch):
    return ((w >> ch) & 1).astype(np.uint8)


def rising(x):
    return np.nonzero((x[1:] == 1) & (x[:-1] == 0))[0] + 1


sclk = rising(b(SCLK_CH))
d = b(DATA_CH)[sclk]
fr = b(FRM_CH)[sclk]
starts = [s for s in np.nonzero(fr == 1)[0] if s + 40 <= len(d) and d[s] == 1]
rows = []
for s in starts:
    v = 0
    for j in range(1, 40):
        v = (v << 1) | int(d[s + j])
    st = (v >> 23) & 0xffff
    rows.append((sclk[s] / sr * 1e3,               # time, ms
                 (st >> 13) & 1,                    # locked
                 (v >> 13) & 1,                     # stream_ok
                 (v >> 14) & 1,                     # kill
                 (v >> 6) & 7,                      # fade
                 (v >> 11) & 1,                     # muten
                 (v >> 10) & 1,                     # gain == NOM
                 (v >> 9) & 1,                      # gain == 0
                 (v >> 0) & 1))                     # xq_seen
if not rows:
    sys.exit("no status frame")
print("frames %d, span %.1f ms" % (len(rows), rows[-1][0] - rows[0][0]))

KEYS = ("locked", "stream_ok", "kill", "fade", "muten", "gain_nom", "gain_zero", "xq_seen")
prev = rows[0]
t_prev = rows[0][0]
print("t_ms   " + "  ".join(k[:9].rjust(9) for k in KEYS))
print("%8.2f " % t_prev + "  ".join(("%9s" % (FADE.get(x, x) if k == "fade" else x))
                                     for k, x in zip(KEYS, prev[1:])))
for r in rows[1:]:
    if r[1:] != prev[1:]:
        dt = r[0] - t_prev
        print("%8.2f " % r[0] + "  ".join(("%9s" % (FADE.get(x, x) if k == "fade" else x))
                                          for k, x in zip(KEYS, r[1:])) +
              "   dt=%.2f ms" % dt)
        prev = r
        t_prev = r[0]
