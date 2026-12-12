# Verify one SLogic .sr capture of the DBG_MBD=11 image:
#  - input health from the FPGA echo (J3.1 BCK=D6, J3.2 LRCK=D3, J3.3 DIN=D7)
#  - the status frame on J3.6/7/8 (D0 data, D1 sclk, D2 frame)
#  - the MBD code stream from the image-10 taps (L1..L7 = D14,D12,D13,D15,D8,D10,D9)
# Usage: verify_sig.py <capture.sr>
import sys
import zipfile

import numpy as np

sr = 25e6
BCK_CH, LRCK_CH, DIN_CH = 6, 3, 7
DATA_CH, SCLK_CH, FRM_CH = 0, 1, 2
MBD_L = [14, 12, 13, 15, 8, 10, 9]
STATUS_BITS = {15: "ok_raw", 14: "run", 13: "locked", 12: "geared", 11: "timeout",
               10: "rate_ok", 9: "fs_ok", 8: "udf", 7: "ovf", 6: "late",
               5: "rx_ovf", 4: "slot_err", 0: "dmode"}


def load(path):
    z = zipfile.ZipFile(path)
    parts = sorted([n for n in z.namelist() if n.startswith("logic-1-")],
                   key=lambda n: int(n.rsplit("-", 1)[1]))
    raw = np.frombuffer(b"".join(z.read(n) for n in parts), dtype="<u2")
    return raw.astype(np.uint32)


def bit(w, ch):
    return ((w >> ch) & 1).astype(np.uint8)


def rising(x):
    return np.nonzero((x[1:] == 1) & (x[:-1] == 0))[0] + 1


p = sys.argv[1]
w = load(p)
dur = len(w) / sr
b = lambda ch: bit(w, ch)

bck, lr, din = rising(b(BCK_CH)), rising(b(LRCK_CH)), rising(b(DIN_CH))
iv = np.diff(lr)
nom = float(np.median(iv)) if len(iv) else 0.0
short = int((iv < 0.5 * nom).sum()) if nom else 0
long_ = int((iv > 1.5 * nom).sum()) if nom else 0
print("INPUT  BCK=%.4f MHz  LRCK=%.1f Hz  nominal=%.1f  short=%d  long=%d  DIN=%.1fk/s  BCK/frame=%.2f" %
      (len(bck) / dur / 1e6, len(lr) / dur, nom, short, long_, len(din) / dur / 1e3,
       (len(bck) / max(len(lr), 1))))

d = b(DATA_CH)[rising(b(SCLK_CH))]
fr = b(FRM_CH)[rising(b(SCLK_CH))]
good = [s for s in np.nonzero(fr == 1)[0] if s + 40 <= len(d) and d[s] == 1]
frames = []
for s in good:
    v = 0
    for j in range(1, 40):
        v = (v << 1) | int(d[s + j])
    frames.append(v)
if frames:
    v, c = np.unique(np.array(frames), return_counts=True)
    wd = int(v[np.argmax(c)])
    st, src = (wd >> 23) & 0xffff, (wd >> 15) & 0xff
    fl = [n for bitpos, n in sorted(STATUS_BITS.items()) if (st >> bitpos) & 1]
    print("STATUS ok=%d kill=%d kill_seen=%d stream_ok=%d gain_nom=%d gain_zero=%d "
          "fade=%d muten=%d xq25=%d src=0x%02x [%s]" %
          ((st >> 15) & 1, (wd >> 14) & 1, (wd >> 3) & 1, (wd >> 13) & 1,
           (wd >> 10) & 1, (wd >> 9) & 1, (wd >> 6) & 7, (wd >> 11) & 1,
           (wd >> 5) & 1, src, ",".join(fl)))
else:
    print("STATUS no frame")

cs = np.zeros(len(w), dtype=np.int64)
for k, ch in enumerate(MBD_L):
    cs |= (b(ch).astype(np.int64) << k)
cs = np.where(cs >= 64, cs - 128, cs)
print("MBD    distinct=%d mean=%.2f min=%d max=%d |code|<=1=%.1f%%" %
      (len(np.unique(cs)), cs.mean(), cs.min(), cs.max(),
       100.0 * np.mean(np.abs(cs) <= 1)))
