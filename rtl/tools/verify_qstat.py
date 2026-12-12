# Decode the DBG_MBD=12 status frame (J3.6/7/8 -> D0/D1/D2) and the I2S echo,
# reporting the WHOLE capture (not just the most common frame), so a short kill or
# a transient state cannot be hidden (verifier V-17). The LRCK glitch metric uses
# the measured nominal period (median), so 96/192 kHz are not misclassified (V-15).
#
# Frame: 40 bits, MSB first, one per fs tick:
#   sync(1) | dbg_status[15:0] | fault_src[7:0] | kill | stream_ok | spi_done |
#   muten | gain==NOM | gain==0 | fade[2:0] | xq[25] | latch[23] |
#   kill_seen | gnom_seen | ok_seen | xq_seen
import sys
import zipfile

import numpy as np

p = sys.argv[1]
z = zipfile.ZipFile(p)
parts = sorted([n for n in z.namelist() if n.startswith("logic-1-")],
               key=lambda n: int(n.rsplit("-", 1)[1]))
w = np.frombuffer(b"".join(z.read(n) for n in parts), dtype="<u2").astype(np.uint32)
sr = 25e6
dur = len(w) / sr


def b(ch):
    return ((w >> ch) & 1).astype(np.uint8)


def rising(x):
    return np.nonzero((x[1:] == 1) & (x[:-1] == 0))[0] + 1


bck, lr, din = rising(b(6)), rising(b(3)), rising(b(7))
iv = np.diff(lr)
nom = float(np.median(iv)) if len(iv) else 0.0
short = int((iv < 0.5 * nom).sum()) if nom else 0
long_ = int((iv > 1.5 * nom).sum()) if nom else 0
print("INPUT BCK=%.4fMHz LRCK=%.1fHz nominal=%.1f glitch/short=%d long=%d DIN=%.1fk/s BCK/frame=%.2f" %
      (len(bck) / dur / 1e6, len(lr) / dur, nom, short, long_, len(din) / dur / 1e3,
       len(bck) / max(len(lr), 1)))

sclk = rising(b(1))
d = b(0)[sclk]
fr = b(2)[sclk]
good = [s for s in np.nonzero(fr == 1)[0] if s + 40 <= len(d) and d[s] == 1]
frames = []
for s in good:
    v = 0
    for j in range(1, 40):
        v = (v << 1) | int(d[s + j])
    frames.append(v)
if not frames:
    print("no status frame"); sys.exit()
a = np.array(frames)
st = (a >> 23) & 0xffff
src = (a >> 15) & 0xff
names = {15: "ok_raw", 14: "run", 13: "locked", 12: "geared", 11: "timeout",
         10: "rate_ok", 9: "fs_ok", 8: "udf", 7: "ovf", 6: "late",
         5: "rx_ovf", 4: "slot_err", 0: "dmode"}
flags_any = [n for bit, n in sorted(names.items()) if ((st >> bit) & 1).any()]
src_any = int(np.bitwise_or.reduce(src)) if len(src) else 0
fl = lambda a_, bit: 100.0 * np.mean((a_ >> bit) & 1)
print("FRAMES n=%d distinct=%d  ok_raw=%.1f%% stream_ok=%.1f%% gain_nom=%.1f%% "
      "kill_frames=%d (%.2f%%) kill_seen=%.1f%%" %
      (len(a), len(np.unique(a)), fl(st, 15), fl(a, 13), fl(a, 10),
       int(((a >> 14) & 1).sum()), fl(a, 14), fl(a, 3)))
fade = (a >> 6) & 7
print("       fade=%d..%d  muten=%.1f%% gain_zero=%.1f%% xq25=%.1f%% latch23=%.1f%% "
      "xq_seen=%.1f%% ok_seen=%.1f%% src_any=0x%02x status_any=[%s]" %
      (fade.min(), fade.max(), fl(a, 11), fl(a, 9), fl(a, 5), fl(a, 4),
       fl(a, 0), fl(a, 1), src_any, ",".join(flags_any)))
# transitions of the key state bits (a 1-frame event is visible here)
for nm, bit in (("kill", 14), ("stream_ok", 13), ("ok_raw_in_status", 15)):
    x = ((a >> bit) & 1).astype(np.int8)
    print("       %s transitions=%d" % (nm, int((x[1:] != x[:-1]).sum())))
