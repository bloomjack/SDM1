"""I2S / left-justified PCM decoder for srzip captures.

Design rules learned on the bench:
  * sample DIN in the middle of the BCK high phase (data changes on the falling
    edge), with a 3-point majority vote; count disagreements instead of hiding
    them;
  * derive fs from LRCK, never from a guessed constant;
  * derive slot width from measured BCK edges per frame unless explicitly set;
  * decode only the meaningful source word (`data_bits`), so a 16-bit source in
    a 32-bit slot is compared in 16-bit codes, not padded 24-bit codes.
"""
import json
import os
from dataclasses import dataclass, field

import numpy as np

from .srzip import Capture, SrError


class DecodeError(Exception):
    pass


@dataclass
class MapSpec:
    name: str = "inline"
    bck: int = 0
    lrck: int = 1
    din: int = 2
    data_bits: int = 24
    slot_bits: int = None
    msb_offset: int = 1
    format: str = "i2s"          # i2s | lj
    lrck_left_low: bool = True
    channels: int = 2
    flags: dict = field(default_factory=dict)
    note: str = ""

    @classmethod
    def from_dict(cls, d):
        known = {f for f in cls.__dataclass_fields__}
        data = {k: v for k, v in d.items() if k in known}
        spec = cls(**data)
        spec.validate()
        return spec

    def validate(self):
        for name in ("bck", "lrck", "din"):
            value = getattr(self, name)
            if not isinstance(value, int) or value < 0:
                raise DecodeError("map.%s must be a non-negative int" % name)
        if self.data_bits not in (8, 15, 16, 18, 20, 24, 32):
            raise DecodeError("map.data_bits=%r is not a supported word size"
                              % self.data_bits)
        if self.format not in ("i2s", "lj"):
            raise DecodeError("map.format must be 'i2s' or 'lj'")
        if self.channels not in (1, 2):
            raise DecodeError("map.channels must be 1 or 2")
        if self.msb_offset < 0:
            raise DecodeError("map.msb_offset must be >= 0")


def map_dirs():
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)
    return [os.path.join(root, "maps")]


def load_map(ref):
    """Load a map from a JSON path or by name from maps/."""
    if isinstance(ref, MapSpec):
        return ref
    if isinstance(ref, dict):
        return MapSpec.from_dict(ref)
    text = str(ref)
    candidates = []
    if text.lower().endswith(".json") or os.path.sep in text or "/" in text:
        candidates.append(text)
    else:
        for directory in map_dirs():
            candidates.append(os.path.join(directory, text + ".json"))
            candidates.append(os.path.join(directory, text))
    for path in candidates:
        if os.path.isfile(path):
            with open(path, "r", encoding="utf-8") as fh:
                return MapSpec.from_dict(json.load(fh))
    raise DecodeError("map %r not found (tried: %s)" % (ref, ", ".join(candidates)))


def marker_codes(n, bits):
    """mirror of siggen.marker_codes (LFSR 0xACE1, +-(FS-1))."""
    full = (1 << (bits - 1)) - 1
    state = 0xACE1
    out = np.empty(max(0, n), dtype=np.int64)
    for i in range(out.size):
        bit = ((state >> 0) ^ (state >> 2) ^ (state >> 3) ^ (state >> 5)) & 1
        state = ((state >> 1) | (bit << 15)) & 0xFFFF
        out[i] = full if (state & 1) else -full
    return out


@dataclass
class DecodeResult:
    left: np.ndarray
    right: np.ndarray
    data_bits: int
    slot_bits: int
    channels: int
    edge_bits: np.ndarray
    frame_edges: int
    frames_kept: int
    frames_dropped: int
    bit_disagreements: int
    bit_strobe_samples: int
    bck_hz: float
    lrck_hz: float
    rate: float
    marker_index: int = -1
    marker_match: int = 0
    notes: list = field(default_factory=list)

    @property
    def frames(self):
        return int(self.left.size)

    @property
    def fs(self):
        return self.lrck_hz

    @property
    def fs_ppm(self):
        # ppm relative to the nearest standard audio rate, informational only
        for nominal in (32000, 44100, 48000, 88200, 96000, 176400, 192000):
            if abs(self.lrck_hz - nominal) / nominal < 0.05:
                return (self.lrck_hz - nominal) / nominal * 1e6
        return None

    def summary(self):
        ppm = self.fs_ppm
        return {
            "frames_kept": self.frames_kept,
            "frames_dropped": self.frames_dropped,
            "bck_hz": self.bck_hz,
            "lrck_hz": self.lrck_hz,
            "fs_ppm_vs_standard": None if ppm is None else round(ppm, 3),
            "slot_bits": self.slot_bits,
            "data_bits": self.data_bits,
            "channels": self.channels,
            "bit_disagreements": self.bit_disagreements,
            "bit_strobe_samples": self.bit_strobe_samples,
            "marker_index": self.marker_index,
            "marker_match": self.marker_match,
            "notes": list(self.notes),
        }


def _word_values(edge_bits, start, count, data_bits):
    words = np.empty(count, dtype=np.int64)
    for i in range(count):
        base = start + i * 0
        chunk = edge_bits[base:base + data_bits]
        v = 0
        for bit in chunk:
            v = (v << 1) | int(bit)
        if v & (1 << (data_bits - 1)):
            v -= 1 << data_bits
        words[i] = v
    return words


def decode_capture(cap, spec, max_frames=None):
    if cap.probes <= max(spec.bck, spec.lrck, spec.din):
        raise DecodeError("capture has %d probes, map needs D%d/D%d/D%d"
                          % (cap.probes, spec.bck, spec.lrck, spec.din))
    b = cap.bit(spec.bck)
    l = cap.bit(spec.lrck)
    d = cap.bit(spec.din)

    rise = np.flatnonzero((b[1:] == 1) & (b[:-1] == 0)) + 1
    fall = np.flatnonzero((b[1:] == 0) & (b[:-1] == 1)) + 1
    if rise.size < 8 or fall.size < 8:
        raise DecodeError("BCK has too few edges (%d rising, %d falling); "
                          "check map and threshold" % (rise.size, fall.size))

    # one entry per BCK period, sampled in the high phase
    pos = np.searchsorted(fall, rise, side="right")
    valid = pos < fall.size
    rise = rise[valid]
    pos = pos[valid]
    if rise.size < 4:
        raise DecodeError("no complete BCK periods")
    high_len = fall[pos] - rise
    keep = high_len > 0
    rise = rise[keep]
    high_len = high_len[keep]
    pos = pos[keep]

    i1 = rise + np.maximum(1, high_len // 4)
    i2 = rise + high_len // 2
    i3 = rise + np.maximum(1, (3 * high_len) // 4)
    i1 = np.minimum(i1, fall[pos] - 1)
    i2 = np.minimum(i2, fall[pos] - 1)
    i3 = np.minimum(i3, fall[pos] - 1)
    v1, v2, v3 = d[i1], d[i2], d[i3]
    edge_bits = ((v1.astype(np.uint8) + v2.astype(np.uint8) + v3.astype(np.uint8)) >= 2)
    edge_bits = edge_bits.astype(np.uint8)
    disagreements = int(np.count_nonzero((v1 != v2) | (v2 != v3)))
    strobe_samples = int(np.median(high_len))

    l_at = l[rise]
    left_state = 0 if spec.lrck_left_low else 1
    starts = np.flatnonzero((l_at[1:] == left_state) & (l_at[:-1] != left_state)) + 1
    if starts.size < 2:
        raise DecodeError("LRCK frames not detected (%d starts); check polarity"
                          % starts.size)

    periods = np.diff(starts)
    edges_per_frame = int(np.median(periods))
    slot_bits = spec.slot_bits or (edges_per_frame // spec.channels)
    if slot_bits * spec.channels > edges_per_frame:
        raise DecodeError("slot layout mismatch: %d BCK/frame, %d channels x %d bits"
                          % (edges_per_frame, spec.channels, slot_bits))
    if spec.msb_offset + spec.data_bits > slot_bits:
        raise DecodeError("data_bits=%d + msb_offset=%d does not fit slot_bits=%d"
                          % (spec.data_bits, spec.msb_offset, slot_bits))

    starts = starts[starts + edges_per_frame <= edge_bits.size]
    if max_frames:
        starts = starts[:max_frames]

    left = np.empty(starts.size, dtype=np.int64)
    right = np.empty(starts.size, dtype=np.int64)
    for i, s in enumerate(starts):
        base = s + spec.msb_offset
        left[i] = _word_values(edge_bits, base, 1, spec.data_bits)[0]
        if spec.channels == 2:
            right[i] = _word_values(edge_bits, base + slot_bits, 1, spec.data_bits)[0]
    if spec.channels == 1:
        right = np.zeros_like(left)

    def rate_from(edges):
        if edges.size < 2:
            return 0.0
        span = float(edges[-1] - edges[0])
        return cap.rate * (edges.size - 1) / span if span else 0.0

    lr_rise = np.flatnonzero((l[1:] == 1) & (l[:-1] == 0)) + 1
    lrck_hz = rate_from(lr_rise)
    bck_hz = rate_from(rise)
    if lrck_hz <= 0:
        lrck_hz = bck_hz / edges_per_frame if edges_per_frame else 0.0
    if bck_hz <= 0:
        bck_hz = lrck_hz * edges_per_frame

    expected_frames = int(round(cap.duration_s * lrck_hz)) if lrck_hz else starts.size
    dropped = max(0, expected_frames - starts.size)

    result = DecodeResult(left=left, right=right, data_bits=spec.data_bits,
                          slot_bits=slot_bits, channels=spec.channels,
                          edge_bits=edge_bits, frame_edges=edges_per_frame,
                          frames_kept=int(starts.size), frames_dropped=dropped,
                          bit_disagreements=disagreements,
                          bit_strobe_samples=strobe_samples,
                          bck_hz=bck_hz, lrck_hz=lrck_hz, rate=cap.rate)
    idx, match = find_marker(result.left, spec.data_bits)
    result.marker_index = idx
    result.marker_match = match
    if edges_per_frame not in (slot_bits * spec.channels, slot_bits * spec.channels + 1):
        result.notes.append("BCK/frame=%d but slot layout implies %d"
                            % (edges_per_frame, slot_bits * spec.channels))
    return result


def find_marker(values, data_bits, length=64):
    """Find the siggen LFSR marker in a decoded channel. Returns (index, match)."""
    if values.size < length:
        return -1, 0
    expected = marker_codes(length, data_bits)
    best_i, best_m = -1, 0
    for i in range(0, values.size - length + 1):
        m = int(np.count_nonzero(values[i:i + length] == expected))
        if m > best_m:
            best_i, best_m = i, m
            if m == length:
                break
    if best_m < length * 3 // 4:
        return -1, best_m
    return best_i, best_m


def slice_frames(result, start, count=None):
    """Return a DecodeResult view over [start, start+count) frames."""
    stop = result.frames if count is None else min(result.frames, start + count)
    if start < 0 or start >= stop:
        raise DecodeError("frame slice %d:%s is empty" % (start, stop))
    sub = DecodeResult(
        left=result.left[start:stop].copy(), right=result.right[start:stop].copy(),
        data_bits=result.data_bits, slot_bits=result.slot_bits,
        channels=result.channels, edge_bits=result.edge_bits,
        frame_edges=result.frame_edges,
        frames_kept=stop - start, frames_dropped=0,
        bit_disagreements=result.bit_disagreements,
        bit_strobe_samples=result.bit_strobe_samples,
        bck_hz=result.bck_hz, lrck_hz=result.lrck_hz, rate=result.rate,
        marker_index=-1, marker_match=0, notes=list(result.notes))
    return sub
