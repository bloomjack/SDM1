# Decode the DBG_MBD=13 MBD taps (BCK on D14, L1..L7 on D12,D13,D15,D8,D10,D9,D11)
# and reconstruct the audio: sample the 7-bit code at every BCK rising edge (5.6448 MHz),
# low-pass + decimate by 128 (resample_poly, Kaiser anti-alias), write a 44.1 kHz WAV.
# Bus A (left) only: the taps expose mbd_bck/mbd_w; bus B (right) is on J6.
import sys
import wave
import zipfile

import numpy as np
from scipy.signal import resample_poly

BCK = 14
L = [12, 13, 15, 8, 10, 9, 11]      # L1..L7 (LSB first)
FS_CODE_HZ = 5.6448e6                  # BCK = 128 * 44.1 kHz
FS_OUT_HZ = 44100.0

p = sys.argv[1]
wav_out = sys.argv[2] if len(sys.argv) > 2 else None
z = zipfile.ZipFile(p)
parts = sorted([n for n in z.namelist() if n.startswith("logic-1-")],
               key=lambda n: int(n.rsplit("-", 1)[1]))
w = np.frombuffer(b"".join(z.read(n) for n in parts), dtype="<u2").astype(np.uint32)
sr = 25e6


def b(ch):
    return ((w >> ch) & 1).astype(np.uint8)


bck = b(BCK)
rise = np.nonzero((bck[1:] == 1) & (bck[:-1] == 0))[0] + 1
code = np.zeros(len(rise), dtype=np.int64)
for k, ch in enumerate(L):
    code |= (b(ch)[rise].astype(np.int64) << k)
code = np.where(code >= 64, code - 128, code)      # 7-bit two's complement, mid-tread

dur = len(w) / sr
rate = len(rise) / dur
print("capture %.1f ms, BCK edges %d -> %.4f MHz, codes %d" %
      (dur * 1e3, len(rise), rate / 1e6, len(code)))
print("code mean %.3f, min %d, max %d, |code|<=1 %.1f%%" %
      (code.mean(), code.min(), code.max(), 100.0 * np.mean(np.abs(code) <= 1)))

# low-pass + decimate by 128 (anti-alias filter designed by scipy)
y = resample_poly(code.astype(np.float64), 1, 128, window=("kaiser", 10.0))
# full scale: code mean 63 == gain*FS, GAIN_NOM = 0.805 -> raw includes the gain
x_raw = y / 63.0
x_nom = x_raw / 0.805
print("audio: %d samples @ %.0f Hz (%.1f ms)" % (len(x_raw), FS_OUT_HZ, len(x_raw) / FS_OUT_HZ * 1e3))

# measure on a steady middle segment
n = min(len(x_raw), int(0.1 * FS_OUT_HZ))
seg = x_raw[len(x_raw)//2 - n//2: len(x_raw)//2 + n//2]
win = np.hanning(n)
X = np.fft.rfft(seg * win) * 2 / np.sum(win)
f = np.fft.rfftfreq(n, 1 / FS_OUT_HZ)
band = (f > 20) & (f < 20000)
k = np.argmax(np.abs(X) * band)
peak = np.abs(X[k])
print("peak %.1f Hz, %.2f dBFS (raw, 0.805 incl.), %.2f dBFS (normalized /0.805)" %
      (f[k], 20 * np.log10(max(peak, 1e-12)), 20 * np.log10(max(peak / 0.805, 1e-12))))
# in-band residual (exclude the peak bin and its neighbours)
mask = band.copy()
mask[max(0, k - 3):k + 4] = False
res = np.sqrt(np.sum(np.abs(X[mask]) ** 2))
print("in-band residual (no peak) %.1f dBFS, peak/residual %.1f dB" %
      (20 * np.log10(max(res, 1e-12)), 20 * np.log10(max(peak, 1e-12) / max(res, 1e-12))))
# harmonics 2..5
for h in (2, 3, 4, 5):
    fh = f[k] * h
    if fh >= 20000:
        break
    kh = np.argmin(np.abs(f - fh))
    print("  H%d %5.0f Hz: %+6.1f dBc" % (h, fh, 20 * np.log10(max(abs(X[kh]), 1e-12) / max(peak, 1e-12))))

if wav_out:
    q = np.clip(np.round(x_raw * 8388607.0), -8388608, 8388607).astype(np.int32)
    with wave.open(wav_out, "wb") as fw:
        fw.setnchannels(1)
        fw.setsampwidth(3)
        fw.setframerate(int(FS_OUT_HZ))
        b3 = b"".join(int(v).to_bytes(4, "little", signed=True)[:3] for v in q)
        fw.writeframes(b3)
    print("wrote", wav_out)
