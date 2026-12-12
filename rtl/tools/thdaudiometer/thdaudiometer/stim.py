"""Stimulus manifests, source loading and bit-exact transparency checks."""
import hashlib
import json
import wave
from dataclasses import dataclass

import numpy as np


class StimError(Exception):
    pass


@dataclass
class Source:
    path: str
    fs: int
    bits: int
    channels: int
    left: np.ndarray
    right: np.ndarray
    sha256: str = None

    @property
    def frames(self):
        return int(self.left.size)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _unpack_24(raw):
    b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3)
    v = (b[:, 0].astype(np.int32) | (b[:, 1].astype(np.int32) << 8)
         | (b[:, 2].astype(np.int32) << 16))
    v = np.where(v & 0x800000, v - (1 << 24), v)
    return v.astype(np.int64)


def load_source(path, bits=None, fs=None, channels=None):
    text = str(path)
    sha = sha256_file(text)
    if text.lower().endswith(".wav"):
        try:
            wf = wave.open(text, "rb")
        except wave.Error as exc:
            raise StimError("cannot read WAV %s: %s" % (text, exc))
        with wf:
            nch = wf.getnchannels()
            sw = wf.getsampwidth()
            fs_w = wf.getframerate()
            raw = wf.readframes(wf.getnframes())
        if sw == 2:
            data = np.frombuffer(raw, dtype="<i2").astype(np.int64)
            bits_w = 16
        elif sw == 3:
            data = _unpack_24(raw)
            bits_w = 24
        elif sw == 4:
            data = np.frombuffer(raw, dtype="<i4").astype(np.int64)
            bits_w = 32
        else:
            raise StimError("unsupported WAV sample width %d bytes" % sw)
        data = data.reshape(-1, nch)
        left = data[:, 0].copy()
        right = data[:, 1].copy() if nch > 1 else np.zeros_like(left)
        return Source(path=text, fs=fs_w, bits=bits_w, channels=nch,
                      left=left, right=right, sha256=sha)

    if bits is None or fs is None:
        raise StimError("raw source needs --bits and --fs")
    channels = channels or 2
    raw = open(text, "rb").read()
    if bits == 16:
        data = np.frombuffer(raw, dtype="<i2").astype(np.int64)
    elif bits == 24:
        data = _unpack_24(raw)
    elif bits == 32:
        data = np.frombuffer(raw, dtype="<i4").astype(np.int64)
    else:
        raise StimError("raw bits must be 16/24/32")
    data = data.reshape(-1, channels)
    left = data[:, 0].copy()
    right = data[:, 1].copy() if channels > 1 else np.zeros_like(left)
    return Source(path=text, fs=int(fs), bits=int(bits), channels=channels,
                  left=left, right=right, sha256=sha)


def best_lag(a, b):
    """Lag of b inside a (>=0) maximizing normalized-free cross-correlation."""
    a = np.asarray(a, dtype=np.float64)
    b = np.asarray(b, dtype=np.float64)
    a = a - a.mean()
    b = b - b.mean()
    if a.size < b.size:
        return 0
    n = 1 << int(np.ceil(np.log2(a.size + b.size)))
    corr = np.fft.irfft(np.fft.rfft(a, n) * np.conj(np.fft.rfft(b, n)), n)
    limit = a.size - b.size + 1
    if limit <= 0:
        return 0
    return int(np.argmax(corr[:limit]))


def compare_transparency(decoded, source, max_lag_search=True):
    """Compare decoded integer codes with the source codes.

    Alignment is by cross-correlation of the full records. The comparison uses
    the overlap, so a capture of any window inside a looped source works.
    """
    dl = np.asarray(decoded.left, dtype=np.int64)
    dr = np.asarray(decoded.right, dtype=np.int64)
    sl = np.asarray(source.left, dtype=np.int64)
    sr = np.asarray(source.right, dtype=np.int64)
    if dl.size >= sl.size:
        lag = best_lag(dl, sl) if max_lag_search else 0
        n = min(dl.size - lag, sl.size)
        a, b = dl[lag:lag + n], sl[:n]
        ar, br = dr[lag:lag + n], sr[:n]
        offset_dec, offset_src = lag, 0
    else:
        lag = best_lag(sl, dl) if max_lag_search else 0
        n = min(sl.size - lag, dl.size)
        a, b = dl[:n], sl[lag:lag + n]
        ar, br = dr[:n], sr[lag:lag + n]
        offset_dec, offset_src = 0, lag
    if n <= 0:
        raise StimError("no overlap between capture and source")
    diff = a - b
    diff_r = ar - br
    return {
        "source": source.path,
        "source_sha256": source.sha256,
        "source_frames": source.frames,
        "decoded_frames": int(dl.size),
        "compared_frames": int(n),
        "offset_decoded": int(offset_dec),
        "offset_source": int(offset_src),
        "mismatch_count": int(np.count_nonzero(diff) + np.count_nonzero(diff_r)),
        "mismatch_lsb_max": int(max(np.max(np.abs(diff)), np.max(np.abs(diff_r)))),
        "mean_abs_diff_lsb": round(float((np.mean(np.abs(diff)) + np.mean(np.abs(diff_r))) / 2.0), 6),
        "exact": bool(np.all(diff == 0) and np.all(diff_r == 0)),
        "left_only": {
            "mismatch_count": int(np.count_nonzero(diff)),
            "max_abs": int(np.max(np.abs(diff))),
        },
        "right_only": {
            "mismatch_count": int(np.count_nonzero(diff_r)),
            "max_abs": int(np.max(np.abs(diff_r))),
        },
    }


def build_sweep_seq(freqs, fs, bits, channels=2, amp_db=-6.0, tone_ms=70.0,
                    guard_ms=10.0, marker=64, loop_guard_ms=5.0):
    """A seq.json with marker+guard+tone per point, safe for --loop playback."""
    segs = []
    tone_n = max(1, int(round(tone_ms * fs / 1000.0)))
    guard_n = max(1, int(round(guard_ms * fs / 1000.0)))
    loop_n = max(1, int(round(loop_guard_ms * fs / 1000.0)))
    for f in freqs:
        segs.append({"type": "marker", "samples": marker})
        segs.append({"type": "silence", "samples": guard_n})
        segs.append({"type": "tone", "samples": tone_n, "wave": "sine",
                     "freq": float(f), "amp": float(amp_db)})
        segs.append({"type": "silence", "samples": loop_n})
    return {
        "version": 1,
        "sample_rate": int(fs),
        "channels": int(channels),
        "bit_depth": int(bits),
        "segments": segs,
    }


def build_tone_seq(freq, fs, bits, channels=2, amp_db=-6.0, tone_ms=70.0,
                   guard_ms=10.0, marker=64, loop_guard_ms=5.0):
    return build_sweep_seq([freq], fs, bits, channels=channels, amp_db=amp_db,
                           tone_ms=tone_ms, guard_ms=guard_ms, marker=marker,
                           loop_guard_ms=loop_guard_ms)


def write_json(path, obj):
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(obj, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
