# Decode the DBG_MBD=11 status frame (J3.6/7/8 -> D0/D1/D2) from a SLogic .sr
# capture, together with the image-10 MBD tap (J3.33..40 -> D14/D12/D13/D15/
# D8/D10/D9/D11) so the status and the actual MBD codes come from the same
# netlist and the same capture.
#
# Frame: 40 bits, MSB first, one frame per fs tick:
#   sync(1) | dbg_status[15:0] | fault_src[7:0] | kill | stream_ok | spi_done |
#   muten | gain==NOM | gain==0 | fade_state[2:0] | xq[25] | latch[23] |
#   kill_seen | gnom_seen | ok_seen | xq_seen
#
# Usage:
#   stat_decode.py cap.sr            # status frame + MBD gated by D14 = BCK (DBG_MBD=1)
#   stat_decode.py cap.sr --nobck    # status frame + raw code histogram (DBG_MBD=10/11)
#   stat_decode.py --selftest
import sys
import zipfile
from collections import Counter

import numpy as np

DATA_CH, SCLK_CH, FRM_CH = 0, 1, 2          # J3.6, J3.7, J3.8
MBD_BCK = 14
MBD_L_BCK = [12, 13, 15, 8, 10, 9, 11]      # DBG_MBD=1: L1..L7 after BCK on D14
MBD_L_TAP = [14, 12, 13, 15, 8, 10, 9]      # DBG_MBD=10/11: L1..L7, no BCK
MBD_L = MBD_L_BCK

STATUS_BITS = {15: "ok_raw", 14: "run", 13: "locked", 12: "geared", 11: "timeout",
               10: "rate_ok", 9: "fs_ok", 8: "udf", 7: "ovf", 6: "late",
               5: "rx_ovf", 4: "slot_err", 0: "dmode"}
SRC_BITS = ["core_udf", "core_ovf", "core_late", "rx_ovf", "slot_err",
            "dt_ovf", "mbd_ovf", "sdm_sat"]
FADE = {0: "MUTED", 1: "UNMUTE", 2: "FADEIN", 3: "IDLE", 4: "FADEOUT", 5: "FLUSH"}


def load(path):
    z = zipfile.ZipFile(path)
    meta = z.read("metadata").decode("ascii", "replace")
    sr = None
    for line in meta.splitlines():
        if line.startswith("samplerate="):
            v = line.split("=")[1].split()[0]
            sr = float(v) * (1e6 if "MHz" in line else 1.0)
    parts = sorted([n for n in z.namelist() if n.startswith("logic-1-")],
                   key=lambda n: int(n.rsplit("-", 1)[1]))
    raw = np.frombuffer(b"".join(z.read(n) for n in parts), dtype="<u2")
    return raw.astype(np.uint32), sr


def synth():
    """Synthetic capture: 8800 frames of a known status word + MBD code 13."""
    sr = 25e6
    PB = 14                       # samples per status bit (1.786 MHz SCLK)
    bits = [1]                    # sync
    dbg = (1 << 15) | (1 << 14) | (1 << 13) | (1 << 9)   # ok_raw, run, locked, fs_ok
    src = 0
    word = (dbg << 23) | (src << 15) | (0 << 14) | (1 << 13) | (1 << 12) | \
           (1 << 11) | (1 << 10) | (0 << 9) | (3 << 6) | (1 << 5) | (1 << 4) | \
           (0 << 3) | (1 << 2) | (1 << 1) | (1 << 0)
    for j in range(38, -1, -1):
        bits.append((word >> j) & 1)
    k = np.arange(PB)
    sclk1 = (k >= PB // 2).astype(np.uint8)
    data1 = np.repeat(np.array(bits, dtype=np.uint8), PB)
    frm1 = (np.repeat(np.arange(40), PB) == 0).astype(np.uint8)
    nf = 8800
    w = np.zeros(40 * PB * nf, dtype=np.uint32)
    w |= np.tile(data1, nf).astype(np.uint32)
    w |= (np.tile(sclk1, 40 * nf) << 1).astype(np.uint32)
    w |= (np.tile(frm1, nf) << 2).astype(np.uint32)
    n = len(w)
    bck = np.tile(np.array([0, 0, 1, 1], dtype=np.uint32), n // 4 + 1)[:n]
    w |= bck << 14
    code = 13                     # 0b0001101 -> L1..L7
    for b, ch in enumerate(MBD_L):
        w |= np.uint32(((code >> b) & 1) << ch)
    return w, sr


def bit(w, ch):
    return ((w >> ch) & 1).astype(np.uint8)


def rising(x):
    return np.nonzero((x[1:] == 1) & (x[:-1] == 0))[0] + 1


def dec(frame):
    def f(hi, lo):
        return (frame >> lo) & ((1 << (hi - lo + 1)) - 1)
    st = f(38, 23)
    src = f(22, 15)
    return {
        "dbg_status": st,
        "fault_src": src,
        "kill": f(14, 14),
        "stream_ok": f(13, 13),
        "spi_done": f(12, 12),
        "muten": f(11, 11),
        "gain_nom": f(10, 10),
        "gain_zero": f(9, 9),
        "fade": f(8, 6),
        "xq25": f(5, 5),
        "latch23": f(4, 4),
        "kill_seen": f(3, 3),
        "gnom_seen": f(2, 2),
        "ok_seen": f(1, 1),
        "xq_seen": f(0, 0),
        "status_flags": [n for b, n in sorted(STATUS_BITS.items()) if (st >> b) & 1],
        "src_flags": [SRC_BITS[i] for i in range(8) if (src >> i) & 1],
    }


path = sys.argv[1]
NO_BCK = len(sys.argv) > 2 and sys.argv[2] == "--nobck"
if NO_BCK:
    MBD_L = MBD_L_TAP
if path == "--selftest":
    w, sr = synth()
else:
    w, sr = load(path)
dur = len(w) / sr
print("capture %.3f ms, samplerate %.1f MHz" % (dur * 1e3, sr / 1e6))

sclk = bit(w, SCLK_CH)
rise = rising(sclk)
print("SCLK rising edges %d -> %.3f MHz" % (len(rise), len(rise) / dur / 1e6))

d = bit(w, DATA_CH)[rise]
fr = bit(w, FRM_CH)[rise]

# frame starts: the SCLK edge that sees FRAME high (one per frame)
starts = np.nonzero(fr == 1)[0]
good = [s for s in starts if s + 40 <= len(d) and d[s] == 1]
if not good:
    print("no status frame (image is not DBG_MBD=11, or J3.6..8 not driven) - MBD only")
frames = []
for s in good:
    word = 0
    for j in range(1, 40):
        word = (word << 1) | int(d[s + j])
    frames.append(word)
print("frames %d, SCLK/frame %.2f (expect 40)" %
      (len(frames), len(rise) / max(len(frames), 1)))

cnt = Counter(frames)
if frames:
    print("\ndistinct frames: %d" % len(cnt))
for word, c in (cnt.most_common(8) if frames else []):
    q = dec(word)
    print("  %5.1f%% fade=%-7s stream_ok=%d kill=%d kill_seen=%d gain_nom=%d gnom_seen=%d "
          "xq25=%d xq_seen=%d src=%s" %
          (100.0 * c / len(frames), FADE.get(q["fade"], "?"), q["stream_ok"], q["kill"],
           q["kill_seen"], q["gain_nom"], q["gnom_seen"], q["xq25"], q["xq_seen"],
           ",".join(q["src_flags"]) or "-"))

q = dec(cnt.most_common(1)[0][0]) if frames else None
if q:
    print("\nlast/most-common status word detail:")
    print("  dbg_status=0x%04x flags=%s" % (q["dbg_status"], ",".join(q["status_flags"]) or "-"))
    print("  fault_src =0x%02x %s" % (q["fault_src"], ",".join(q["src_flags"]) or "-"))
    print("  spi_done=%d muten=%d gain_zero=%d fade=%s" %
          (q["spi_done"], q["muten"], q["gain_zero"], FADE.get(q["fade"], "?")))

# MBD codes in the same capture
if NO_BCK:
    cs = np.zeros(len(w), dtype=np.int64)
    for k, ch in enumerate(MBD_L):
        cs |= (bit(w, ch).astype(np.int64) << k)
    cs = np.where(cs >= 64, cs - 128, cs)
    vals, counts = np.unique(cs, return_counts=True)
    top = sorted(zip(counts, vals), reverse=True)[:6]
    print("MBD (no BCK on the pod): distinct codes=%d, |code|<=1: %.1f%%, top: %s" %
          (len(vals), 100.0 * np.mean(np.abs(cs) <= 1),
           ", ".join("%d x%.1f%%" % (v, 100.0 * c / len(cs)) for c, v in top)))
    codes = cs
else:
    bck = bit(w, MBD_BCK)
    br = rising(bck)
    codes = np.zeros(len(br), dtype=np.int64)
    for k, ch in enumerate(MBD_L):
        codes |= (bit(w, ch)[br].astype(np.int64) << k)
    codes = np.where(codes >= 64, codes - 128, codes)
    print("\nMBD: %d codes, %.3f MHz, min %d max %d mean %.3f, |code|<=1: %.1f%%" %
          (len(codes), len(br) / dur / 1e6, codes.min(), codes.max(), codes.mean(),
           100.0 * np.mean(np.abs(codes) <= 1)))

if not q:
    print("\nVERDICT: no status frame (cannot judge); |MBD code|<=1: %.1f%%" %
          (100.0 * np.mean(np.abs(codes) <= 1)))
else:
    ok = q["stream_ok"] and q["gain_nom"] and q["xq_seen"] and abs(codes.mean()) > 3
    print("\nVERDICT: %s" % ("datapath OK (stream_ok, gain nominal, xq present, MBD code live)"
                            if ok else "datapath NOT healthy - see the flags above"))
