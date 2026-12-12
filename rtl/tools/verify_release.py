# Decode the release (DBG_MBD=0) slow status taps on J3.33..40.
# J3.33=D14 stream_ok, J3.34=D12 locked, J3.35=D13 fs_ok, J3.36=D15 udf,
# J3.37=D8 ovf, J3.38=D10 late, J3.39=D9 rx_ovf, J3.40=D11 slot_err.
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


bck, lr = rising(b(6)), rising(b(3))
iv = np.diff(lr)
nom = float(np.median(iv)) if len(iv) else 0.0
short = int((iv < 0.5 * nom).sum()) if nom else 0
long_ = int((iv > 1.5 * nom).sum()) if nom else 0
print("BCK=%.4f MHz LRCK=%.1f Hz nominal=%.1f short=%d long=%d BCK/frame=%.2f" %
      (len(bck) / dur / 1e6, len(lr) / dur, nom, short, long_,
       len(bck) / max(len(lr), 1)))
m = {"stream_ok": 14, "locked": 12, "fs_ok": 13, "udf": 15,
     "ovf": 8, "late": 10, "rx_ovf": 9, "slot_err": 11}
for n, ch in m.items():
    print("  %-9s = %.1f%%" % (n, 100 * b(ch).mean()))
