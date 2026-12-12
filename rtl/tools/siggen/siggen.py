#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""siggen - deterministic test-signal generator for the primer25k_sdm bench.

Outputs WAV / raw PCM / $readmemh hex, or streams to a USB audio device in
WASAPI exclusive mode.  See `python siggen.py <command> --help`.

Commands: devices, caps, dc, ramp, step, tone, multitone, arbitrary, silence,
          seq, play, check, selftest.

Exit codes: 0 ok, 2 usage, 3 device, 4 stream, 5 check failed,
            6 format not supported, 7 volume/mute.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import struct
import sys
import tempfile
import threading
import time
from datetime import datetime, timezone

import numpy as np

try:
    import sounddevice as sd
    HAVE_SD = True
    SD_ERROR = None
except Exception as exc:  # pragma: no cover - depends on installation
    sd = None
    HAVE_SD = False
    SD_ERROR = str(exc)

VERSION = "1.1"
EXIT_OK = 0
EXIT_USAGE = 2
EXIT_DEVICE = 3
EXIT_STREAM = 4
EXIT_CHECK = 5
EXIT_FORMAT = 6
EXIT_VOLUME = 7

CAPS_RATES = (32000, 44100, 48000, 88200, 96000, 176400, 192000)
CAPS_BITS = (16, 24, 32)
DTYPE = {16: "int16", 24: "int24", 32: "int32"}
BYTES_PER = {16: 2, 24: 3, 32: 4}
MARKER_LEN = 64


class Fail(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def fail(code, message):
    raise Fail(code, message)


def round_away(values):
    arr = np.asarray(values, dtype=np.float64)
    return np.where(arr >= 0.0, np.floor(arr + 0.5), np.ceil(arr - 0.5)).astype(np.int64)


def round_away1(value):
    value = float(value)
    return int(math.floor(value + 0.5)) if value >= 0 else int(math.ceil(value - 0.5))


def fs_code(bits):
    return 1 << (bits - 1)


def parse_pair(text):
    parts = [p.strip() for p in str(text).split(",") if p.strip()]
    if not parts:
        fail(EXIT_USAGE, "empty value list")
    if len(parts) > 2:
        fail(EXIT_USAGE, "expected one value or L,R pair: %s" % text)
    return parts[0], (parts[1] if len(parts) == 2 else None)


def level_code(text, bits, default_unit):
    raw = str(text).strip().lower()
    unit = default_unit
    for suffix, u in (("dbfs", "db"), ("db", "db"), ("lsb", "lsb"), ("fs", "frac"), ("frac", "frac")):
        if raw.endswith(suffix):
            unit = u
            raw = raw[: -len(suffix)]
            break
    try:
        value = float(raw)
    except ValueError:
        fail(EXIT_USAGE, "bad level value: %s" % text)
    full = fs_code(bits)
    if unit == "db":
        if not math.isfinite(value):
            fail(EXIT_USAGE, "non-finite level")
        code = round_away1((10.0 ** (value / 20.0)) * full)
    elif unit == "lsb":
        code = round_away1(value)
    else:
        code = round_away1(value * full)
    return code


class Signal:
    def __init__(self, fs, bits, left, right=None, notes=None):
        self.fs = int(fs)
        self.bits = int(bits)
        self.left = np.asarray(left, dtype=np.int64)
        if right is not None:
            right = np.asarray(right, dtype=np.int64)
        self.right = right
        self.notes = list(notes or [])

    @property
    def channels(self):
        return 2 if self.right is not None else 1

    @property
    def frames(self):
        return int(self.left.size)

    def validate(self):
        full = fs_code(self.bits)
        if self.bits not in (16, 24, 26, 32):
            fail(EXIT_USAGE, "unsupported bit depth: %d" % self.bits)
        for name, arr in (("left", self.left), ("right", self.right)):
            if arr is None:
                continue
            if arr.ndim != 1:
                fail(EXIT_USAGE, "%s channel is not 1-D" % name)
            if arr.size != self.left.size:
                fail(EXIT_USAGE, "channel lengths differ")
            if arr.size and (int(arr.max()) > full - 1 or int(arr.min()) < -full):
                fail(EXIT_USAGE, "%s channel clips full scale" % name)

    def peak(self):
        peak = int(np.abs(self.left).max()) if self.left.size else 0
        if self.right is not None and self.right.size:
            peak = max(peak, int(np.abs(self.right).max()))
        return peak


def make_signal(fs, bits, left, right, channels, notes=None):
    if channels == 1:
        right = None
    elif right is None:
        right = left.copy()
    sig = Signal(fs, bits, left, right, notes)
    sig.validate()
    return sig


def gen_dc(n, bits, code_l, code_r, channels):
    left = np.full(n, int(code_l), dtype=np.int64)
    right = np.full(n, int(code_r), dtype=np.int64)
    return make_signal(0, bits, left, right, channels)


def gen_ramp(n, bits, start_l, end_l, start_r, end_r, channels):
    def ramp(count, start, end):
        if count <= 0:
            return np.empty(0, dtype=np.int64)
        if count == 1:
            return np.array([start], dtype=np.int64)
        k = np.arange(count, dtype=np.int64)
        den = count - 1
        num = np.int64(end - start) * k
        q = np.where(num >= 0, (num + den // 2) // den, -((-num + den // 2) // den))
        return (np.int64(start) + q).astype(np.int64)

    left = ramp(n, start_l, end_l)
    right = ramp(n, start_r, end_r)
    return make_signal(0, bits, left, right, channels)


def gen_step(n, bits, at, from_l, to_l, from_r, to_r, channels):
    at = max(0, min(n, int(at)))
    left = np.empty(n, dtype=np.int64)
    left[:at] = from_l
    left[at:] = to_l
    right = np.empty(n, dtype=np.int64)
    right[:at] = from_r
    right[at:] = to_r
    return make_signal(0, bits, left, right, channels)


def gen_tone(n, fs, bits, wave_name, freq, amp_l, amp_r, phase_l, phase_r, channels,
             cycles=None, duty=0.5):
    k = np.arange(n, dtype=np.float64)
    if cycles is not None and n > 0:
        frac_base = float(cycles) * k / float(n)
    else:
        frac_base = float(freq) * k / float(fs)

    def shape(base_frac, amplitude, phase_deg):
        frac = np.mod(base_frac + float(phase_deg) / 360.0, 1.0)
        phase = 2.0 * math.pi * frac
        if wave_name == "cos":
            val = np.cos(phase)
        elif wave_name == "square":
            val = np.where(frac < float(duty), 1.0, -1.0)
        elif wave_name == "triangle":
            val = (2.0 / math.pi) * np.arcsin(np.clip(np.sin(phase), -1.0, 1.0))
        elif wave_name == "saw":
            val = 2.0 * frac - 1.0
        else:
            val = np.sin(phase)
        return round_away(val * float(amplitude))

    left = shape(frac_base, amp_l, phase_l)
    if channels == 1:
        right = None
    elif amp_r == -amp_l and (phase_r - phase_l) % 360 == 180:
        right = -left
    else:
        right = shape(frac_base, amp_r, phase_r)
    return make_signal(fs, bits, left, right, channels)


def gen_silence(n, bits, channels):
    left = np.zeros(n, dtype=np.int64)
    right = np.zeros(n, dtype=np.int64)
    return make_signal(0, bits, left, right, channels)


def marker_codes(n, bits):
    full = fs_code(bits) - 1
    state = 0xACE1
    out = np.empty(max(0, n), dtype=np.int64)
    for i in range(out.size):
        bit = ((state >> 0) ^ (state >> 2) ^ (state >> 3) ^ (state >> 5)) & 1
        state = ((state >> 1) | (bit << 15)) & 0xFFFF
        out[i] = full if (state & 1) else -full
    return out


def gen_marker(n, bits, channels):
    left = marker_codes(n, bits)
    right = -left
    return make_signal(0, bits, left, right, channels)


def gen_multitone(n, fs, bits, tones, channels, norm=None, peak_db=-1.0):
    k = np.arange(n, dtype=np.float64)
    left = np.zeros(n, dtype=np.float64)
    right = np.zeros(n, dtype=np.float64)
    for tone in tones:
        freq = float(tone["freq"])
        amp_db = float(tone.get("amp_db", -6.0))
        phase = math.radians(float(tone.get("phase_deg", 0.0)))
        amp = 10.0 ** (amp_db / 20.0)
        left += amp * np.sin(2.0 * math.pi * freq * k / fs + phase)
        right += amp * np.sin(2.0 * math.pi * freq * k / fs + phase)
    full = fs_code(bits)
    peak = max(float(np.abs(left).max()), float(np.abs(right).max())) if n else 0.0
    if norm == "peak":
        target = (10.0 ** (peak_db / 20.0)) * full
        scale = (target / peak) if peak > 0 else 0.0
    else:
        scale = full
        if peak * scale > full - 1:
            fail(EXIT_USAGE, "multitone peak exceeds full scale; use --norm peak")
    left_codes = round_away(left * scale)
    right_codes = round_away(right * scale)
    return make_signal(fs, bits, left_codes, right_codes, channels)


def gen_arbitrary(n, fs, bits, rows, channels, interp="linear", norm=None, peak_db=-1.0):
    rows = np.asarray(rows, dtype=np.float64)
    if not np.all(np.isfinite(rows)):
        fail(EXIT_USAGE, "arbitrary source contains non-finite values")
    if rows.ndim == 1:
        rows = rows.reshape(-1, 1)
    if rows.size == 0:
        fail(EXIT_USAGE, "arbitrary source is empty")
    if rows.shape[1] == 1:
        rows = np.hstack([rows, rows])
    elif rows.shape[1] < 2:
        fail(EXIT_USAGE, "arbitrary source needs 1 or 2 columns")
    src_l = rows[:, 0]
    src_r = rows[:, 1]
    if n <= 0:
        n = src_l.size
    if n != src_l.size:
        if interp != "linear":
            fail(EXIT_USAGE, "arbitrary source length %d != samples %d" % (src_l.size, n))
        grid = np.linspace(0.0, 1.0, n)
        src_l = np.interp(grid, np.linspace(0.0, 1.0, src_l.size), src_l)
        src_r = np.interp(grid, np.linspace(0.0, 1.0, src_r.size), src_r)
    full = fs_code(bits)
    peak = max(float(np.abs(src_l).max()), float(np.abs(src_r).max())) if n else 0.0
    if norm == "peak":
        target = (10.0 ** (peak_db / 20.0)) * full
        scale = (target / peak) if peak > 0 else 0.0
    else:
        scale = full
        if peak > 1.0:
            fail(EXIT_USAGE, "arbitrary source exceeds |1.0|; use --norm peak")
    left = round_away(src_l * scale)
    right = round_away(src_r * scale)
    return make_signal(fs, bits, left, right, channels)


def interleave_codes(codes_l, codes_r, channels):
    if channels == 1 or codes_r is None:
        return codes_l
    out = np.empty(codes_l.size * 2, dtype=np.int64)
    out[0::2] = codes_l
    out[1::2] = codes_r
    return out


def codes_to_bytes(codes, bits):
    if bits == 16:
        return np.clip(codes, -32768, 32767).astype("<i2").tobytes()
    if bits == 24:
        v = (codes.astype(np.int64) & 0xFFFFFF).astype(np.uint32)
        buf = np.empty((codes.size, 3), dtype=np.uint8)
        buf[:, 0] = (v & 0xFF).astype(np.uint8)
        buf[:, 1] = ((v >> 8) & 0xFF).astype(np.uint8)
        buf[:, 2] = ((v >> 16) & 0xFF).astype(np.uint8)
        return buf.tobytes()
    if bits == 32:
        return np.clip(codes, -(1 << 31), (1 << 31) - 1).astype("<i4").tobytes()
    fail(EXIT_FORMAT, "bit depth %d cannot be stored as PCM" % bits)


def bytes_to_codes(data, bits):
    if bits == 16:
        return np.frombuffer(data, dtype="<i2").astype(np.int64)
    if bits == 24:
        raw = np.frombuffer(data, dtype=np.uint8)
        raw = raw[: (raw.size // 3) * 3].reshape(-1, 3).astype(np.int64)
        val = raw[:, 0] | (raw[:, 1] << 8) | (raw[:, 2] << 16)
        return np.where(val >= (1 << 23), val - (1 << 24), val)
    if bits == 32:
        return np.frombuffer(data, dtype="<i4").astype(np.int64)
    fail(EXIT_FORMAT, "bit depth %d cannot be read as PCM" % bits)


def wav_header(fs, bits, channels, data_len):
    block_align = channels * (bits // 8)
    fmt_chunk = b"fmt " + struct.pack("<IHHIIHH", 16, 1, channels, fs,
                                      fs * block_align, block_align, bits)
    if data_len + 72 <= 0xFFFFFFFF:
        head = b"RIFF" + struct.pack("<I", 36 + data_len) + b"WAVE"
        return head + fmt_chunk + b"data" + struct.pack("<I", data_len)
    riff_size = 72 + data_len
    ds64 = b"ds64" + struct.pack("<IQQQI", 28, riff_size, data_len,
                                 data_len // block_align, 0)
    return (b"RF64" + struct.pack("<I", 0xFFFFFFFF) + b"WAVE" + ds64 + fmt_chunk
            + b"data" + struct.pack("<I", 0xFFFFFFFF))


def write_wav(path, sig):
    codes = interleave_codes(sig.left, sig.right, sig.channels)
    data = codes_to_bytes(codes, sig.bits)
    with open(path, "wb") as fh:
        fh.write(wav_header(sig.fs, sig.bits, sig.channels, len(data)))
        fh.write(data)
    return len(data)


def read_wav(path):
    with open(path, "rb") as fh:
        blob = fh.read()
    if blob[:4] not in (b"RIFF", b"RF64") or blob[8:12] != b"WAVE":
        fail(EXIT_USAGE, "not a RIFF/RF64 WAVE file: %s" % path)
    pos = 12
    fmt = None
    data = None
    ds64_data = None
    while pos + 8 <= len(blob):
        cid = blob[pos:pos + 4]
        size = struct.unpack("<I", blob[pos + 4:pos + 8])[0]
        body = pos + 8
        if cid == b"ds64":
            ds64_data = struct.unpack("<Q", blob[body + 8:body + 16])[0]
        elif cid == b"fmt ":
            fmt = struct.unpack("<HHIIHH", blob[body:body + 16])
        elif cid == b"data":
            length = size
            if length == 0xFFFFFFFF and ds64_data is not None:
                length = ds64_data
            data = blob[body:body + length]
        pos = body + size + (size & 1)
    if fmt is None or data is None:
        fail(EXIT_USAGE, "WAVE file lacks fmt or data chunk: %s" % path)
    audio_format, channels, fs, _, _, bits = fmt
    if audio_format not in (1, 0xFFFE):
        fail(EXIT_USAGE, "unsupported WAVE format tag %d" % audio_format)
    if channels not in (1, 2):
        fail(EXIT_USAGE, "unsupported channel count %d" % channels)
    if bits not in (16, 24, 32):
        fail(EXIT_USAGE, "unsupported WAVE bit depth %d" % bits)
    codes = bytes_to_codes(data, bits)
    codes = codes[: (codes.size // channels) * channels]
    frames = codes.size // channels
    left = codes[0::channels]
    right = codes[1::channels] if channels == 2 else None
    return Signal(fs, bits, left, right)


def write_raw(path, sig):
    codes = interleave_codes(sig.left, sig.right, sig.channels)
    data = codes_to_bytes(codes, sig.bits)
    with open(path, "wb") as fh:
        fh.write(data)
    return len(data)


def hex_split_paths(path):
    stem, ext = os.path.splitext(path)
    return stem + "_l" + ext, stem + "_r" + ext


def hex_lines(codes, bits):
    width = (bits + 3) // 4
    mask = (1 << bits) - 1
    for start in range(0, codes.size, 65536):
        block = codes[start:start + 65536]
        vals = (block & mask).tolist()
        yield "".join("%0*X\n" % (width, v) for v in vals)


def write_hex(path, sig):
    bits = sig.bits
    if bits not in (16, 24, 26, 32):
        fail(EXIT_FORMAT, "hex sink does not support %d bits" % bits)
    if sig.channels == 2:
        paths = hex_split_paths(path)
        for target, codes in ((paths[0], sig.left), (paths[1], sig.right)):
            with open(target, "w", encoding="ascii") as fh:
                for chunk in hex_lines(codes, bits):
                    fh.write(chunk)
        return {"files": list(paths), "samples_per_channel": sig.frames}
    with open(path, "w", encoding="ascii") as fh:
        for chunk in hex_lines(sig.left, bits):
            fh.write(chunk)
    return {"files": [path], "samples_per_channel": sig.frames}


def infer_format(path, explicit):
    if explicit:
        return explicit
    ext = os.path.splitext(path)[1].lower()
    if ext == ".wav":
        return "wav"
    if ext == ".hex":
        return "hex"
    return "raw"


def write_signal(sig, path, fmt):
    fmt = infer_format(path, fmt)
    if fmt == "wav":
        if sig.bits not in (16, 24, 32):
            fail(EXIT_FORMAT, "WAV supports 16/24/32 bits, not %d" % sig.bits)
        size = write_wav(path, sig)
        return {"format": "wav", "file": path, "bytes": size}
    if fmt == "raw":
        if sig.bits not in (16, 24, 32):
            fail(EXIT_FORMAT, "raw PCM supports 16/24/32 bits, not %d" % sig.bits)
        size = write_raw(path, sig)
        return {"format": "raw", "file": path, "bytes": size}
    info = write_hex(path, sig)
    info["format"] = "hex"
    return info


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def resolve_meta(args, fs=None, bits=None, channels=None):
    fs = args.fs or fs or 48000
    bits = args.bits or bits or 24
    channels = args.channels or channels or 2
    if bits not in (16, 24, 26, 32):
        fail(EXIT_USAGE, "unsupported bit depth %d" % bits)
    if channels not in (1, 2):
        fail(EXIT_USAGE, "channels must be 1 or 2")
    return int(fs), int(bits), int(channels)


def resolve_samples(args, fs):
    samples = getattr(args, "samples", None)
    dur = getattr(args, "dur", None)
    if samples is not None and dur is not None:
        fail(EXIT_USAGE, "use either --samples or --dur, not both")
    if samples is not None:
        if samples <= 0:
            fail(EXIT_USAGE, "samples must be positive")
        return int(samples)
    if dur is not None:
        if dur <= 0:
            fail(EXIT_USAGE, "duration must be positive")
        return int(round(float(dur) * fs))
    return int(fs)


def emit(args, report, lines):
    if getattr(args, "json", None):
        text = json.dumps(report, indent=2, ensure_ascii=False)
        if args.json == "-":
            print(text)
        else:
            with open(args.json, "w", encoding="utf-8") as fh:
                fh.write(text + "\n")
    if getattr(args, "json", None) != "-":
        for line in lines:
            print(line)


def base_report(command):
    return {"tool": "siggen", "version": VERSION, "command": command}


def signal_summary(sig):
    return {
        "fs": sig.fs,
        "bits": sig.bits,
        "channels": sig.channels,
        "frames": sig.frames,
        "seconds": (sig.frames / float(sig.fs)) if sig.fs else None,
        "peak_lsb": sig.peak(),
    }


def save_and_report(args, sig, command, extra=None):
    if sig.fs <= 0:
        fail(EXIT_USAGE, "sample rate must be positive")
    info = write_signal(sig, args.out, args.format)
    report = base_report(command)
    report.update(signal_summary(sig))
    report.update(info)
    files = info.get("files") or []
    if "file" in info:
        files = [info["file"], *files]
    if len(files) == 1:
        report["sha256"] = sha256_file(files[0])
    else:
        report["sha256"] = {path: sha256_file(path) for path in files}
    if extra:
        report.update(extra)
    lines = ["wrote %s: %d frames @ %d Hz, %d bit, %d ch"
             % (info.get("format"), sig.frames, sig.fs, sig.bits, sig.channels)]
    for path in files:
        lines.append("  %s" % path)
    if sig.notes:
        for note in sig.notes:
            lines.append("  note: %s" % note)
    emit(args, report, lines)
    return EXIT_OK


def parse_tones(text):
    tones = []
    for item in str(text).split(";"):
        item = item.strip()
        if not item:
            continue
        parts = [p.strip() for p in item.split(":")]
        try:
            values = [float(parts[0]),
                      float(parts[1]) if len(parts) > 1 else -6.0,
                      float(parts[2]) if len(parts) > 2 else 0.0]
        except ValueError:
            fail(EXIT_USAGE, "bad tone spec: %s" % item)
        if not all(math.isfinite(v) for v in values) or values[0] <= 0:
            fail(EXIT_USAGE, "bad tone spec: %s" % item)
        tones.append({"freq": values[0], "amp_db": values[1], "phase_deg": values[2]})
    if not tones:
        fail(EXIT_USAGE, "no tones given")
    return tones


def cmd_dc(args):
    fs, bits, channels = resolve_meta(args)
    n = resolve_samples(args, fs)
    l_text, r_text = parse_pair(args.level)
    code_l = level_code(l_text, bits, args.unit)
    code_r = level_code(r_text if r_text is not None else l_text, bits, args.unit)
    if getattr(args, "antiphase", False) and channels == 2 and r_text is None:
        code_r = -code_l
    if channels == 1:
        code_r = code_l
    sig = gen_dc(n, bits, code_l, code_r, channels)
    sig.fs = fs
    return save_and_report(args, sig, "dc", {"level_lsb": [code_l, code_r]})


def cmd_ramp(args):
    fs, bits, channels = resolve_meta(args)
    n = resolve_samples(args, fs)
    s_l, s_r = parse_pair(args.start)
    e_l, e_r = parse_pair(args.end)
    start_l = level_code(s_l, bits, args.unit)
    end_l = level_code(e_l, bits, args.unit)
    start_r = level_code(s_r if s_r is not None else s_l, bits, args.unit)
    end_r = level_code(e_r if e_r is not None else e_l, bits, args.unit)
    if channels == 1:
        start_r, end_r = start_l, end_l
    sig = gen_ramp(n, bits, start_l, end_l, start_r, end_r, channels)
    sig.fs = fs
    return save_and_report(args, sig, "ramp", {})


def cmd_step(args):
    fs, bits, channels = resolve_meta(args)
    n = resolve_samples(args, fs)
    a_l, a_r = parse_pair(args.from_level)
    b_l, b_r = parse_pair(args.to_level)
    from_l = level_code(a_l, bits, args.unit)
    to_l = level_code(b_l, bits, args.unit)
    from_r = level_code(a_r if a_r is not None else a_l, bits, args.unit)
    to_r = level_code(b_r if b_r is not None else b_l, bits, args.unit)
    if channels == 1:
        from_r, to_r = from_l, to_l
    at = args.at if args.at is not None else n // 2
    sig = gen_step(n, bits, at, from_l, to_l, from_r, to_r, channels)
    sig.fs = fs
    return save_and_report(args, sig, "step", {"at": at})


def cmd_tone(args):
    fs, bits, channels = resolve_meta(args)
    if args.freq <= 0:
        fail(EXIT_USAGE, "--freq must be positive")
    if args.wave == "square" and not (0.0 < args.duty < 1.0):
        fail(EXIT_USAGE, "--duty must be between 0 and 1")
    a_l, a_r = parse_pair(args.amp)
    p_l, p_r = parse_pair(args.phase)
    amp_l = level_code(a_l, bits, args.amp_unit)
    amp_r = level_code(a_r if a_r is not None else a_l, bits, args.amp_unit)
    phase_l = float(p_l)
    phase_r = float(p_r if p_r is not None else p_l)
    if getattr(args, "antiphase", False) and channels == 2 and a_r is None and p_r == p_l:
        phase_r = phase_l + 180.0
    if channels == 1:
        amp_r, phase_r = amp_l, phase_l
    if amp_l > fs_code(bits) - 1:
        amp_l = fs_code(bits) - 1
    if amp_r > fs_code(bits) - 1:
        amp_r = fs_code(bits) - 1
    if args.cycles is not None:
        if args.samples is not None or args.dur is not None:
            fail(EXIT_USAGE, "--cycles cannot be combined with --samples/--dur")
        if args.freq <= 0:
            fail(EXIT_USAGE, "--cycles needs a positive --freq")
        n = int(round(args.cycles * fs / float(args.freq)))
        if n <= 0:
            fail(EXIT_USAGE, "--cycles gives zero samples")
        sig = gen_tone(n, fs, bits, args.wave, args.freq, amp_l, amp_r,
                       phase_l, phase_r, channels, cycles=args.cycles, duty=args.duty)
    else:
        n = resolve_samples(args, fs)
        sig = gen_tone(n, fs, bits, args.wave, args.freq, amp_l, amp_r,
                       phase_l, phase_r, channels, duty=args.duty)
    return save_and_report(args, sig, "tone", {"freq": args.freq, "wave": args.wave})


def cmd_multitone(args):
    fs, bits, channels = resolve_meta(args)
    n = resolve_samples(args, fs)
    tones = parse_tones(args.tones)
    sig = gen_multitone(n, fs, bits, tones, channels, args.norm, args.peak_db)
    return save_and_report(args, sig, "multitone", {"tones": tones})


def cmd_arbitrary(args):
    fs, bits, channels = resolve_meta(args)
    try:
        rows = np.loadtxt(args.csv, delimiter=",", comments="#", ndmin=1)
    except Exception as exc:
        fail(EXIT_USAGE, "cannot read CSV %s: %s" % (args.csv, exc))
    n = args.samples if args.samples is not None else 0
    sig = gen_arbitrary(n, fs, bits, rows, channels, args.interp, args.norm, args.peak_db)
    return save_and_report(args, sig, "arbitrary", {"source": args.csv})


def cmd_silence(args):
    fs, bits, channels = resolve_meta(args)
    n = resolve_samples(args, fs)
    sig = gen_silence(n, bits, channels)
    sig.fs = fs
    return save_and_report(args, sig, "silence", {})


def _level_from_segment(seg, base, side, bits, default_unit):
    candidates = []
    if side:
        candidates.append((base + "_" + side, default_unit))
        candidates.append((base + "_db_" + side, "db"))
        candidates.append((base + "_lsb_" + side, "lsb"))
    candidates.append((base, default_unit))
    candidates.append((base + "_db", "db"))
    candidates.append((base + "_lsb", "lsb"))
    for key, unit in candidates:
        if key in seg:
            return level_code(seg[key], bits, unit)
    return None


def _segment_length(seg, base_dir):
    if not isinstance(seg, dict) or "type" not in seg:
        fail(EXIT_USAGE, "sequence segment must be an object with a type")
    kind = seg["type"]
    if kind == "repeat":
        if "segment" not in seg:
            fail(EXIT_USAGE, "repeat segment lacks 'segment'")
        if seg["segment"].get("type") == "repeat":
            fail(EXIT_USAGE, "nested repeat is not supported")
        count = int(seg.get("count", 1))
        if count < 0:
            fail(EXIT_USAGE, "repeat count must be >= 0")
        return _segment_length(seg["segment"], base_dir) * count
    if kind == "marker":
        return int(seg.get("samples", MARKER_LEN))
    if kind == "arbitrary":
        if "samples" in seg:
            return int(seg["samples"])
        path = os.path.join(base_dir, seg.get("csv", ""))
        if not seg.get("csv") or not os.path.exists(path):
            fail(EXIT_USAGE, "arbitrary segment needs an existing 'csv' or 'samples'")
        rows = np.loadtxt(path, delimiter=",", comments="#", ndmin=1)
        return int(np.asarray(rows).shape[0])
    if "samples" not in seg:
        fail(EXIT_USAGE, "segment '%s' needs 'samples'" % kind)
    samples = int(seg["samples"])
    if samples < 0:
        fail(EXIT_USAGE, "segment '%s' has negative samples" % kind)
    return samples


def _expand_segment(seg, fs, bits, channels, base_dir):
    kind = seg["type"]
    if kind == "repeat":
        count = int(seg.get("count", 1))
        sub = _expand_segment(seg["segment"], fs, bits, channels, base_dir)
        if count == 0:
            return np.empty(0, dtype=np.int64), (np.empty(0, dtype=np.int64) if channels == 2 else None)
        left = np.tile(sub[0], count)
        right = np.tile(sub[1], count) if channels == 2 else None
        return left, right

    n = _segment_length(seg, base_dir)

    if kind == "marker":
        sig = gen_marker(n, bits, channels)
        return sig.left, sig.right

    if kind == "silence":
        return np.zeros(n, dtype=np.int64), (np.zeros(n, dtype=np.int64) if channels == 2 else None)

    if kind == "dc":
        code_l = _level_from_segment(seg, "level", "l", bits, "frac")
        code_r = _level_from_segment(seg, "level", "r", bits, "frac")
        if code_l is None and code_r is None:
            fail(EXIT_USAGE, "dc segment needs level/level_db/level_lsb")
        if code_l is None:
            code_l = code_r
        if channels == 1:
            code_r = code_l
        if code_r is None:
            code_r = code_l
        sig = gen_dc(n, bits, code_l, code_r, channels)
        return sig.left, sig.right

    if kind == "ramp":
        start_l = _level_from_segment(seg, "start", "l", bits, "frac")
        end_l = _level_from_segment(seg, "end", "l", bits, "frac")
        start_r = _level_from_segment(seg, "start", "r", bits, "frac")
        end_r = _level_from_segment(seg, "end", "r", bits, "frac")
        if start_l is None or end_l is None:
            fail(EXIT_USAGE, "ramp segment needs start/end levels")
        start_r = start_l if start_r is None else start_r
        end_r = end_l if end_r is None else end_r
        if channels == 1:
            start_r, end_r = start_l, end_l
        sig = gen_ramp(n, bits, start_l, end_l, start_r, end_r, channels)
        return sig.left, sig.right

    if kind == "step":
        if "at" not in seg:
            fail(EXIT_USAGE, "step segment needs 'at'")
        from_l = _level_from_segment(seg, "from_level", "l", bits, "frac")
        to_l = _level_from_segment(seg, "to_level", "l", bits, "frac")
        from_r = _level_from_segment(seg, "from_level", "r", bits, "frac")
        to_r = _level_from_segment(seg, "to_level", "r", bits, "frac")
        if from_l is None or to_l is None:
            fail(EXIT_USAGE, "step segment needs from_level/to_level")
        from_r = from_l if from_r is None else from_r
        to_r = to_l if to_r is None else to_r
        if channels == 1:
            from_r, to_r = from_l, to_l
        sig = gen_step(n, bits, int(seg["at"]), from_l, to_l, from_r, to_r, channels)
        return sig.left, sig.right

    if kind == "tone":
        wave = seg.get("wave", "sine")
        freq = float(seg.get("freq", 1000.0))
        amp_l = _level_from_segment(seg, "amp", "l", bits, "db")
        amp_r = _level_from_segment(seg, "amp", "r", bits, "db")
        if amp_l is None:
            fail(EXIT_USAGE, "tone segment needs amp/amp_db/amp_lsb")
        amp_r = amp_l if amp_r is None else amp_r
        phase_l = float(seg.get("phase_l", seg.get("phase", 0.0)))
        phase_r = float(seg.get("phase_r", seg.get("phase", 0.0)))
        if seg.get("antiphase") and phase_r == phase_l:
            phase_r = phase_l + 180.0
        if channels == 1:
            amp_r, phase_r = amp_l, phase_l
        limit = fs_code(bits) - 1
        amp_l = min(amp_l, limit)
        amp_r = min(amp_r, limit)
        sig = gen_tone(n, fs, bits, wave, freq, amp_l, amp_r, phase_l, phase_r, channels,
                       duty=float(seg.get("duty", 0.5)))
        return sig.left, sig.right

    if kind == "multitone":
        tones = seg.get("tones")
        if not tones:
            fail(EXIT_USAGE, "multitone segment needs 'tones'")
        parsed = []
        for tone in tones:
            if isinstance(tone, (list, tuple)):
                parsed.append({"freq": float(tone[0]),
                               "amp_db": float(tone[1]) if len(tone) > 1 else -6.0,
                               "phase_deg": float(tone[2]) if len(tone) > 2 else 0.0})
            else:
                parsed.append(tone)
        sig = gen_multitone(n, fs, bits, parsed, channels,
                            seg.get("norm", "peak"), float(seg.get("peak_db", -1.0)))
        return sig.left, sig.right

    if kind == "arbitrary":
        path = os.path.join(base_dir, seg.get("csv", ""))
        rows = np.loadtxt(path, delimiter=",", comments="#", ndmin=1)
        sig = gen_arbitrary(n, fs, bits, rows, channels,
                            seg.get("interp", "linear"),
                            seg.get("norm"), float(seg.get("peak_db", -1.0)))
        return sig.left, sig.right

    fail(EXIT_USAGE, "unknown segment type: %s" % kind)


def build_segment_map(spec, base_dir):
    """Flatten top-level segments for analysers; repeat children get parent_index/iteration."""
    flat = []
    start = 0
    for top_index, seg in enumerate(spec.get("segments", [])):
        if not isinstance(seg, dict) or "type" not in seg:
            fail(EXIT_USAGE, "sequence segment must be an object with a type")
        if seg["type"] == "repeat":
            count = int(seg.get("count", 1))
            if count < 0:
                fail(EXIT_USAGE, "repeat count must be >= 0")
            sub = seg.get("segment")
            if not isinstance(sub, dict) or "type" not in sub:
                fail(EXIT_USAGE, "repeat segment lacks a valid 'segment'")
            if sub["type"] == "repeat":
                fail(EXIT_USAGE, "nested repeat is not supported")
            frames = _segment_length(sub, base_dir)
            for iteration in range(count):
                flat.append({
                    "index": len(flat),
                    "type": sub["type"],
                    "start_sample": start,
                    "frames": frames,
                    "parent_index": top_index,
                    "iteration": iteration,
                })
                start += frames
        else:
            frames = _segment_length(seg, base_dir)
            flat.append({
                "index": len(flat),
                "type": seg["type"],
                "start_sample": start,
                "frames": frames,
            })
            start += frames
    return flat


def build_sequence(path, args):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            spec = json.load(fh)
    except OSError as exc:
        fail(EXIT_USAGE, "cannot read sequence: %s" % exc)
    except ValueError as exc:
        fail(EXIT_USAGE, "invalid sequence JSON: %s" % exc)
    if spec.get("version") != 1:
        fail(EXIT_USAGE, "sequence version must be 1")
    fs = int(spec.get("sample_rate", 0))
    bits = int(spec.get("bit_depth", 24))
    channels = int(spec.get("channels", 2))
    if fs <= 0:
        fail(EXIT_USAGE, "sequence sample_rate missing")
    if args.fs and int(args.fs) != fs:
        fail(EXIT_USAGE, "--fs %d conflicts with sequence sample_rate %d" % (args.fs, fs))
    if args.bits and int(args.bits) != bits:
        fail(EXIT_USAGE, "--bits %d conflicts with sequence bit_depth %d" % (args.bits, bits))
    if args.channels and int(args.channels) != channels:
        fail(EXIT_USAGE, "--channels %d conflicts with sequence channels %d" % (args.channels, channels))
    if channels not in (1, 2):
        fail(EXIT_USAGE, "sequence channels must be 1 or 2")
    if bits not in (16, 24, 26, 32):
        fail(EXIT_USAGE, "sequence bit_depth must be 16/24/26/32")
    segments = spec.get("segments")
    if not isinstance(segments, list) or not segments:
        fail(EXIT_USAGE, "sequence needs a non-empty segments list")
    base_dir = os.path.dirname(os.path.abspath(path))
    segmap = build_segment_map(spec, base_dir)
    total = sum(entry["frames"] for entry in segmap)
    if total <= 0:
        fail(EXIT_USAGE, "sequence is empty")
    max_bytes = float(args.max_mb) * 1e6
    if total * channels * 8 > max_bytes:
        fail(EXIT_USAGE, "sequence needs %.1f MB > --max-mb %.1f"
             % (total * channels * 8 / 1e6, args.max_mb))

    left_parts = []
    right_parts = []
    for index, seg in enumerate(segments):
        try:
            left, right = _expand_segment(seg, fs, bits, channels, base_dir)
        except Fail:
            raise
        except Exception as exc:
            fail(EXIT_USAGE, "segment %d (%s): %s" % (index, seg.get("type"), exc))
        left_parts.append(left)
        right_parts.append(right if channels == 2 else None)

    left = np.concatenate(left_parts)
    right = np.concatenate(right_parts) if channels == 2 else None
    sig = Signal(fs, bits, left, right)
    sig.validate()
    mapped = sum(entry["frames"] for entry in segmap)
    if mapped != sig.frames:
        fail(EXIT_USAGE, "segment map frames %d != signal frames %d" % (mapped, sig.frames))
    return sig, spec, segmap


def cmd_seq(args):
    sig, spec, segmap = build_sequence(args.script, args)
    extra = {"script": os.path.abspath(args.script), "segments": segmap}
    if not args.out:
        if not args.json:
            fail(EXIT_USAGE, "seq needs --out or --json")
        report = base_report("seq")
        report.update(signal_summary(sig))
        report.update(extra)
        report["sha256"] = None
        emit(args, report, ["rendered %d frames @ %d Hz (report only, no output file)"
                            % (sig.frames, sig.fs)])
        return EXIT_OK
    return save_and_report(args, sig, "seq", extra)


def load_signal_for_play(args):
    if args.script:
        sig, _, _ = build_sequence(args.script, args)
        return sig
    path = args.input
    if not path:
        fail(EXIT_USAGE, "play needs --script or --in")
    if os.path.splitext(path)[1].lower() == ".wav":
        sig = read_wav(path)
        return sig
    fs, bits, channels = resolve_meta(args)
    with open(path, "rb") as fh:
        data = fh.read()
    codes = bytes_to_codes(data, bits)
    codes = codes[: (codes.size // channels) * channels]
    left = codes[0::channels]
    right = codes[1::channels] if channels == 2 else None
    sig = Signal(fs, bits, left, right)
    sig.validate()
    return sig


def require_audio():
    if not HAVE_SD:
        fail(EXIT_DEVICE, "sounddevice is not available: %s (pip install sounddevice)" % SD_ERROR)


def wasapi_extra(exclusive):
    if not hasattr(sd, "WasapiSettings"):
        fail(EXIT_DEVICE, "WASAPI host API is not available in this build")
    return sd.WasapiSettings(exclusive=bool(exclusive))


def list_output_devices():
    require_audio()
    devices = []
    for index, dev in enumerate(sd.query_devices()):
        if int(dev["max_output_channels"]) <= 0:
            continue
        host = sd.query_hostapis(dev["hostapi"])["name"]
        devices.append({
            "index": index,
            "name": dev["name"],
            "hostapi": host,
            "max_output_channels": int(dev["max_output_channels"]),
            "default_samplerate": float(dev["default_samplerate"]),
            "default_low_output_latency": float(dev.get("default_low_output_latency", 0.0)),
        })
    return devices


def find_device(selector):
    require_audio()
    devices = list_output_devices()
    if selector is None:
        default_index = sd.default.device[1]
        for dev in devices:
            if dev["index"] == default_index:
                return dev
        if not devices:
            fail(EXIT_DEVICE, "no audio output devices")
        return devices[0]
    if str(selector).isdigit():
        index = int(selector)
        for dev in devices:
            if dev["index"] == index:
                return dev
        fail(EXIT_DEVICE, "no output device with index %d" % index)
    needle = str(selector).lower()
    matches = [dev for dev in devices if needle in dev["name"].lower()]
    if not matches:
        names = ", ".join("%d:%s" % (d["index"], d["name"]) for d in devices)
        fail(EXIT_DEVICE, "no output device matches %r (have: %s)" % (selector, names))
    if len(matches) > 1:
        wasapi = [dev for dev in matches if "wasapi" in dev["hostapi"].lower()]
        if len(wasapi) == 1:
            return wasapi[0]
        names = ", ".join("%d:%s (%s)" % (d["index"], d["name"], d["hostapi"]) for d in matches)
        fail(EXIT_DEVICE, "device selector %r is ambiguous: %s" % (selector, names))
    return matches[0]


def _endpoint_reading(endpoint, matched):
    volume = endpoint.EndpointVolume
    mute = bool(volume.GetMute())
    try:
        db = float(volume.GetMasterVolumeLevel())
    except Exception:
        scalar = float(volume.GetMasterVolumeLevelScalar())
        db = 20.0 * math.log10(scalar) if scalar > 0 else -96.0
    return {"status": "ok", "db": db, "mute": mute, "match": matched}


def read_endpoint_volume(device_name=None):
    try:
        import warnings
        from pycaw.pycaw import AudioUtilities  # type: ignore
    except Exception:
        return {"status": "unverified", "reason": "pycaw not installed"}
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            if device_name:
                needle = device_name.lower()
                for candidate in AudioUtilities.GetAllDevices():
                    friendly = str(getattr(candidate, "FriendlyName", "") or "")
                    if needle in friendly.lower():
                        try:
                            return _endpoint_reading(candidate, friendly)
                        except Exception:
                            continue
            speakers = AudioUtilities.GetSpeakers()
            return _endpoint_reading(speakers, "default")
    except Exception as exc:
        return {"status": "unverified", "reason": str(exc)}


def probe_format(index, fs, bits, channels, exclusive, seconds=0.1):
    payload = np.zeros(int(round(fs * seconds)) * channels * BYTES_PER[bits], dtype=np.uint8)
    extra = wasapi_extra(exclusive) if exclusive else None
    with sd.RawOutputStream(device=index, samplerate=fs, channels=channels,
                            dtype=DTYPE[bits], extra_settings=extra,
                            blocksize=0, latency="low") as stream:
        stream.write(payload)


def cmd_devices(args):
    devices = list_output_devices()
    report = base_report("devices")
    report["devices"] = devices
    lines = ["%3d  %-40s %-14s ch=%d fs=%g" % (
        dev["index"], dev["name"][:40], dev["hostapi"],
        dev["max_output_channels"], dev["default_samplerate"]) for dev in devices]
    if not devices:
        lines = ["no output devices"]
    emit(args, report, lines)
    return EXIT_OK


def cmd_caps(args):
    device = find_device(args.device)
    host = device["hostapi"].lower()
    if "wasapi" not in host:
        fail(EXIT_FORMAT, "device host API is %r, WASAPI is required for exclusive mode" % device["hostapi"])
    if device["max_output_channels"] < args.channels:
        fail(EXIT_FORMAT, "device exposes %d output channels < %d"
             % (device["max_output_channels"], args.channels))
    rates = [int(x) for x in args.rates.split(",") if x.strip()] if args.rates else list(CAPS_RATES)
    bits_list = [int(x) for x in args.bits_list.split(",") if x.strip()] if args.bits_list else list(CAPS_BITS)
    supported = []
    rejected = []
    verified = [] if args.probe else None
    for fs in rates:
        for bits in bits_list:
            if bits not in DTYPE:
                fail(EXIT_USAGE, "caps supports 16/24/32 bits, not %d" % bits)
            entry = {"fs": fs, "bits": bits, "channels": args.channels}
            try:
                sd.check_output_settings(device=device["index"], samplerate=fs,
                                         channels=args.channels, dtype=DTYPE[bits],
                                         extra_settings=wasapi_extra(True))
                supported.append(entry)
            except Exception as exc:
                rejected.append(dict(entry, reason=str(exc)))
                continue
            if args.probe:
                try:
                    probe_format(device["index"], fs, bits, args.channels, True)
                    verified.append(entry)
                except Exception as exc:
                    rejected.append(dict(entry, probe_reason=str(exc)))

    report = base_report("caps")
    report["device"] = device
    report["mix_format"] = {
        "note": "PortAudio does not expose the Windows mix format",
        "default_samplerate": device["default_samplerate"],
        "max_output_channels": device["max_output_channels"],
    }
    report["supported"] = supported
    report["verified"] = verified
    report["rejected"] = rejected
    report["volume"] = read_endpoint_volume(device["name"])
    report["notes"] = ["192 kHz on the Reflex transport carries 32 BCK/frame = 15 data bits"]

    lines = ["device %d: %s (%s)" % (device["index"], device["name"], device["hostapi"]),
             "WASAPI exclusive, %d channels, probe=%s" % (args.channels, "yes" if args.probe else "no"),
             "  fs      bits  supported  verified"]
    verified_set = {(e["fs"], e["bits"]) for e in (verified or [])}
    for fs in rates:
        for bits in bits_list:
            ok = any(e["fs"] == fs and e["bits"] == bits for e in supported)
            ver = (fs, bits) in verified_set
            lines.append("  %6d  %4d  %-9s  %s" % (fs, bits, "yes" if ok else "no",
                                                  ("yes" if ver else "no") if args.probe else "-"))
    if not supported:
        lines.append("  no exclusive-mode format accepted")
    if args.probe and not verified:
        lines.append("  no format survived the probe")
    emit(args, report, lines)
    return EXIT_OK if supported else EXIT_FORMAT


def prepare_playback_payload(sig):
    if sig.bits not in DTYPE:
        fail(EXIT_FORMAT, "playback supports 16/24/32 bits, not %d" % sig.bits)
    codes = interleave_codes(sig.left, sig.right, sig.channels)
    return codes_to_bytes(codes, sig.bits)


def build_loop_payload(payload, gap_frames, block_align):
    if gap_frames <= 0:
        return payload
    return payload + b"\x00" * (int(gap_frames) * int(block_align))


def write_ready_file(path, data):
    target = os.path.abspath(path)
    directory = os.path.dirname(target)
    if not os.path.isdir(directory):
        fail(EXIT_USAGE, "ready-file directory does not exist: %s" % directory)
    if os.path.isdir(target):
        fail(EXIT_USAGE, "ready-file path is a directory: %s" % target)
    fd = None
    temp_path = None
    try:
        fd, temp_path = tempfile.mkstemp(prefix=os.path.basename(target) + ".",
                                         suffix=".tmp", dir=directory, text=True)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fd = None
            json.dump(data, fh, ensure_ascii=False)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(temp_path, target)
        temp_path = None
    except OSError as exc:
        fail(EXIT_USAGE, "cannot write ready file %s: %s" % (target, exc))
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        if temp_path is not None:
            try:
                os.unlink(temp_path)
            except OSError:
                pass


def cmd_play(args):
    sig = load_signal_for_play(args)
    if args.loop_gap_ms < 0:
        fail(EXIT_USAGE, "--loop-gap-ms must be >= 0")
    if args.loop_gap_ms > 0 and not args.loop:
        fail(EXIT_USAGE, "--loop-gap-ms requires --loop")
    if args.ready_file and not args.dry_run:
        target = os.path.abspath(args.ready_file)
        directory = os.path.dirname(target)
        if not os.path.isdir(directory):
            fail(EXIT_USAGE, "ready-file directory does not exist: %s" % directory)
        if os.path.isdir(target):
            fail(EXIT_USAGE, "ready-file path is a directory: %s" % target)
    device = None
    volume = {"status": "unverified", "reason": "dry run"}
    if not args.dry_run:
        device = find_device(args.device)
        if args.exclusive and "wasapi" not in device["hostapi"].lower():
            fail(EXIT_FORMAT, "device %r uses %s; exclusive mode needs Windows WASAPI"
                 % (device["name"], device["hostapi"]))
        volume = read_endpoint_volume(device["name"])
        if volume.get("status") == "ok":
            if volume.get("mute") or abs(float(volume.get("db", 0.0))) > 0.05:
                if not args.volume_ok:
                    fail(EXIT_VOLUME, "endpoint volume is not 0 dB (db=%s mute=%s); "
                                      "set it or pass --volume-ok" % (volume.get("db"), volume.get("mute")))
        else:
            print("warning: volume state unverified (%s)" % volume.get("reason"), file=sys.stderr)
        if sig.bits not in DTYPE:
            fail(EXIT_FORMAT, "playback supports 16/24/32 bits")
        try:
            sd.check_output_settings(device=device["index"], samplerate=sig.fs,
                                     channels=sig.channels, dtype=DTYPE[sig.bits],
                                     extra_settings=wasapi_extra(args.exclusive))
        except Exception as exc:
            fail(EXIT_FORMAT, "format fs=%d bits=%d ch=%d is not supported: %s"
                 % (sig.fs, sig.bits, sig.channels, exc))

    payload = prepare_playback_payload(sig)
    if not payload:
        fail(EXIT_USAGE, "cannot play an empty signal")
    if args.buffer_ms <= 0:
        fail(EXIT_USAGE, "--buffer-ms must be positive")
    if args.duration is not None and args.duration <= 0:
        fail(EXIT_USAGE, "--duration must be positive")
    block_align = sig.channels * BYTES_PER[sig.bits]
    gap_frames = int(round_away1(args.loop_gap_ms * sig.fs / 1000.0)) if args.loop else 0
    loop_payload = build_loop_payload(payload, gap_frames, block_align)
    playback_payload = loop_payload if args.loop else payload
    loop_period_frames = (len(loop_payload) // block_align) if args.loop else None
    loop_period_s = (loop_period_frames / float(sig.fs)) if loop_period_frames is not None else None
    payload_sha = hashlib.sha256(payload).hexdigest()
    blocksize = max(1, int(round(sig.fs * args.buffer_ms / 1000.0)))
    report = base_report("play")
    report.update(signal_summary(sig))
    report.update({
        "device": None,
        "exclusive": bool(args.exclusive),
        "loop": bool(args.loop),
        "sha256_payload": payload_sha,
        "bytes": len(payload),
        "loop_period_frames": loop_period_frames,
        "loop_period_s": loop_period_s,
        "loop_gap_frames": gap_frames,
        "device_format": None,
        "status_log": [],
    })
    if args.dry_run:
        report["dry_run"] = True
        emit(args, report, ["dry run: %d frames, %.3f s, %d bytes"
                            % (sig.frames, sig.frames / float(sig.fs), len(payload))])
        return EXIT_OK

    state = {"pos": 0, "underflows": 0, "status_events": 0, "frames_done": 0, "status_log": []}
    lock = threading.Lock()
    total = len(playback_payload)

    def callback(outdata, frames, time_info, status):
        if status:
            underflow = bool(getattr(status, "output_underflow", False))
            with lock:
                state["status_events"] += 1
                if underflow:
                    state["underflows"] += 1
                state["status_log"].append({
                    "t_monotonic": time.monotonic(),
                    "kind": "output_underflow" if underflow else "other",
                    "underflow": underflow,
                })
        need = frames * block_align
        with lock:
            pos = state["pos"]
            if pos >= total and not args.loop:
                outdata[:] = b"\x00" * need
                raise sd.CallbackStop
            if pos + need <= total:
                chunk = playback_payload[pos:pos + need]
                state["pos"] = pos + need
            elif args.loop:
                parts = [playback_payload[pos:]]
                remaining = need - len(parts[0])
                while remaining > 0:
                    take = min(remaining, total)
                    parts.append(playback_payload[:take])
                    remaining -= take
                chunk = b"".join(parts)
                state["pos"] = (pos + need) % total
            else:
                tail = playback_payload[pos:]
                chunk = tail + b"\x00" * (need - len(tail))
                state["pos"] = total
            state["frames_done"] += frames
        try:
            outdata[:] = chunk
        except Exception:
            np.frombuffer(outdata, dtype=np.uint8)[:] = np.frombuffer(chunk, dtype=np.uint8)

    stream = None
    started = time.time()
    try:
        stream = sd.RawOutputStream(device=device["index"], samplerate=sig.fs,
                                    channels=sig.channels, dtype=DTYPE[sig.bits],
                                    blocksize=blocksize, latency="low",
                                    extra_settings=wasapi_extra(args.exclusive),
                                    callback=callback)
        stream.start()
        started = time.time()
        try:
            device_format = {
                "fs": int(stream.samplerate),
                "bits": int(sig.bits),
                "channels": int(stream.channels),
            }
        except Exception:
            device_format = {"fs": int(sig.fs), "bits": int(sig.bits), "channels": int(sig.channels)}
        if args.ready_file:
            write_ready_file(args.ready_file, {
                "ready": True,
                "t_monotonic": time.monotonic(),
                "t_wall": datetime.now(timezone.utc).isoformat(),
                "fs": int(sig.fs),
                "bits": int(sig.bits),
                "channels": int(sig.channels),
                "loop": bool(args.loop),
                "frames": int(sig.frames),
                "sha256_payload": payload_sha,
            })
            print("ready", file=sys.stderr, flush=True)
        duration = sig.frames / float(sig.fs)
        if args.loop:
            while args.duration is None or (time.time() - started) < args.duration:
                time.sleep(0.05)
        else:
            deadline = started + duration + 0.2
            while time.time() < deadline and stream.active:
                time.sleep(0.02)
            if stream.active:
                time.sleep(0.05)
    except Fail:
        raise
    except Exception as exc:
        fail(EXIT_STREAM, "playback failed: %s" % exc)
    finally:
        if stream is not None:
            try:
                stream.stop()
                stream.close()
            except Exception:
                pass

    elapsed = time.time() - started
    with lock:
        underflows = state["underflows"]
        frames_done = state["frames_done"]
        status_log = list(state["status_log"])
    if not args.loop:
        frames_done = min(frames_done, sig.frames)
    report.update({
        "device": device,
        "device_format": device_format,
        "volume": volume,
        "elapsed_s": elapsed,
        "frames_done": frames_done,
        "underflows": underflows,
        "status_events": state["status_events"],
        "status_log": status_log,
    })
    lines = ["played %d frames @ %d Hz, %d bit, %d ch on %s"
             % (sig.frames, sig.fs, sig.bits, sig.channels, device["name"]),
             "  elapsed %.3f s, underflows %d, status events %d"
             % (elapsed, underflows, state["status_events"])]
    emit(args, report, lines)
    return EXIT_STREAM if underflows else EXIT_OK


def channel_stats(codes, fs, bits):
    full = fs_code(bits)
    count = int(codes.size)
    if count == 0:
        return {"samples": 0}
    mean = float(codes.mean())
    peak = int(np.abs(codes).max())
    rms = float(np.sqrt(np.mean(codes.astype(np.float64) ** 2)))
    clipped = int(np.count_nonzero((codes >= full - 1) | (codes <= -full)))
    stats = {
        "samples": count,
        "dc_lsb": mean,
        "dc_db": (20.0 * math.log10(abs(mean) / full)) if mean != 0 else None,
        "min_lsb": int(codes.min()),
        "max_lsb": int(codes.max()),
        "peak_lsb": peak,
        "peak_db": (20.0 * math.log10(peak / full)) if peak else None,
        "rms_lsb": rms,
        "rms_db": (20.0 * math.log10(rms / full)) if rms > 0 else None,
        "clipped": clipped,
    }
    centered = codes.astype(np.float64) - mean
    if count >= 64 and float(centered.std()) > 1.0:
        seg = centered[: min(count, 1 << 20)]
        window = np.hanning(seg.size)
        spectrum = np.abs(np.fft.rfft(seg * window))
        if spectrum.size > 2:
            k = int(np.argmax(spectrum[1:]) + 1)
            denom = spectrum[k - 1] - 2.0 * spectrum[k] + spectrum[k + 1] if 0 < k < spectrum.size - 1 else 0.0
            delta = 0.5 * (spectrum[k - 1] - spectrum[k + 1]) / denom if denom != 0 else 0.0
            stats["freq_hz"] = (k + delta) * fs / float(seg.size)
        crossings = int(np.count_nonzero(np.signbit(seg)[1:] != np.signbit(seg)[:-1]))
        stats["freq_zero_cross_hz"] = crossings * fs / (2.0 * seg.size)
    else:
        stats["freq_hz"] = None
        stats["freq_zero_cross_hz"] = None
    return stats


def cmd_check(args):
    if args.input.lower().endswith(".wav"):
        sig = read_wav(args.input)
        if args.fs and int(args.fs) != sig.fs:
            fail(EXIT_USAGE, "WAV fs %d conflicts with --fs %d" % (sig.fs, args.fs))
        if args.bits and int(args.bits) != sig.bits:
            fail(EXIT_USAGE, "WAV bits %d conflicts with --bits %d" % (sig.bits, args.bits))
    else:
        fs, bits, channels = resolve_meta(args)
        with open(args.input, "rb") as fh:
            data = fh.read()
        codes = bytes_to_codes(data, bits)
        codes = codes[: (codes.size // channels) * channels]
        left = codes[0::channels]
        right = codes[1::channels] if channels == 2 else None
        sig = Signal(fs, bits, left, right)
    stats = {"left": channel_stats(sig.left, sig.fs, sig.bits)}
    if sig.right is not None:
        stats["right"] = channel_stats(sig.right, sig.fs, sig.bits)
    report = base_report("check")
    report.update(signal_summary(sig))
    report["file"] = os.path.abspath(args.input)
    report["sha256"] = sha256_file(args.input)
    report["stats"] = stats

    mismatches = []
    for item in args.expect or []:
        if "=" not in item:
            fail(EXIT_USAGE, "expected key=value, got %r" % item)
        key, value = item.split("=", 1)
        key = key.strip()
        try:
            expected = float(value)
        except ValueError:
            fail(EXIT_USAGE, "expected numeric value, got %r" % value)
        actual = None
        if key in stats["left"]:
            actual = stats["left"][key]
        elif key in stats.get("right", {}):
            actual = stats["right"][key]
        if actual is None:
            mismatches.append({"key": key, "expected": expected, "actual": None})
            continue
        default_tol = 0.5 if key.startswith("freq") else (1.0 if "lsb" in key else 0.01)
        tol = args.tol if args.tol is not None else default_tol
        if abs(float(actual) - expected) > tol:
            mismatches.append({"key": key, "expected": expected, "actual": float(actual), "tol": tol})
    report["mismatches"] = mismatches

    lines = ["file %s" % args.input,
             "  %d frames @ %d Hz, %d bit, %d ch, %d samples/ch"
             % (sig.frames, sig.fs, sig.bits, sig.channels,
                stats["left"].get("samples", 0)),
             "  sha256 %s" % report["sha256"]]
    for name in ("left", "right"):
        if name not in stats:
            continue
        st = stats[name]
        lines.append("  %-5s dc=%.1f LSB peak=%.1f dBFS rms=%.1f dBFS freq=%s clipped=%d"
                     % (name, st["dc_lsb"], st["peak_db"] if st["peak_db"] is not None else -999.0,
                        st["rms_db"] if st["rms_db"] is not None else -999.0,
                        ("%.3f Hz" % st["freq_hz"]) if st.get("freq_hz") else "n/a",
                        st["clipped"]))
    if mismatches:
        for item in mismatches:
            lines.append("  MISMATCH %s: expected %s, got %s"
                         % (item["key"], item["expected"], item["actual"]))
    emit(args, report, lines)
    return EXIT_CHECK if mismatches else EXIT_OK


def cmd_selftest(args):
    checks = []
    failures = 0

    def check(name, condition, detail=""):
        nonlocal failures
        checks.append({"name": name, "ok": bool(condition), "detail": detail})
        if not condition:
            failures += 1

    bits = 24
    full = fs_code(bits)

    sig = gen_dc(1000, bits, full // 4, -full // 4, 2)
    sig.fs = 48000
    sig.validate()
    check("dc-constant", bool(np.all(sig.left == full // 4) and np.all(sig.right == -full // 4)))

    sig = gen_ramp(1000, bits, -full // 2, full // 2, -full // 2, full // 2, 1)
    sig.fs = 48000
    sig.validate()
    expected = gen_ramp(1000, bits, -full // 2, full // 2, -full // 2, full // 2, 1)
    check("ramp-formula", bool(np.array_equal(sig.left, expected.left))
          and int(sig.left[0]) == -full // 2 and int(sig.left[-1]) == full // 2)

    sig = gen_tone(2304, 48000, bits, "sine", 1000.0, full // 2, full // 2,
                   0.0, 0.0, 1, cycles=48)
    sig.validate()
    ideal = round_away((full // 2) * np.sin(2.0 * math.pi * 48 * np.arange(2304) / 2304.0))
    check("sine-exact", int(np.abs(sig.left - ideal).max()) <= 1,
          "max error %d LSB" % int(np.abs(sig.left - ideal).max()))
    check("sine-periodic", int(sig.left[0]) == 0 and int(sig.left[-1]) == int(ideal[-1]))

    sq = gen_tone(4800, 48000, bits, "square", 1000.0, full // 2, full // 2, 0.0, 0.0, 1)
    sq_edges = np.flatnonzero(sq.left[1:] != sq.left[:-1]) + 1
    sq_int = np.diff(sq_edges)
    check("square-duty-24", bool(np.all(sq_int == 24)),
          "intervals %s" % np.unique(sq_int).tolist())

    marker = gen_marker(MARKER_LEN, bits, 1)
    check("marker-length", marker.frames == MARKER_LEN)
    check("marker-deterministic", np.array_equal(marker.left, marker_codes(MARKER_LEN, bits)))

    for test_bits in (16, 24, 32):
        codes = np.array([-fs_code(test_bits), -1, 0, 1, fs_code(test_bits) - 1], dtype=np.int64)
        packed = codes_to_bytes(codes, test_bits)
        back = bytes_to_codes(packed, test_bits)
        check("pcm-roundtrip-%d" % test_bits, np.array_equal(codes, back))

    with tempfile.TemporaryDirectory() as tmp:
        sig = gen_tone(4800, 48000, 24, "sine", 997.0, full // 4, full // 4, 0.0, 0.0, 2)
        wav_path = os.path.join(tmp, "t.wav")
        write_wav(wav_path, sig)
        back = read_wav(wav_path)
        check("wav-roundtrip", np.array_equal(back.left, sig.left)
              and np.array_equal(back.right, sig.right)
              and back.fs == sig.fs and back.bits == sig.bits)
        raw_path = os.path.join(tmp, "t.raw")
        write_raw(raw_path, sig)
        raw_back = bytes_to_codes(open(raw_path, "rb").read(), 24)
        check("raw-roundtrip", np.array_equal(raw_back, interleave_codes(sig.left, sig.right, 2)))
        hex_path = os.path.join(tmp, "t.hex")
        write_hex(hex_path, sig)
        left_lines = open(os.path.join(tmp, "t_l.hex"), "r", encoding="ascii").read().split()
        right_lines = open(os.path.join(tmp, "t_r.hex"), "r", encoding="ascii").read().split()
        check("hex-roundtrip", len(left_lines) == sig.frames and len(right_lines) == sig.frames)

        spec = {
            "version": 1,
            "sample_rate": 48000,
            "bit_depth": 24,
            "channels": 2,
            "segments": [
                {"type": "marker", "samples": MARKER_LEN},
                {"type": "dc", "samples": 100, "level": 0.25, "level_r": -0.25},
                {"type": "ramp", "samples": 50, "start": -0.25, "end": 0.25},
            ],
        }
        spec_path = os.path.join(tmp, "seq.json")
        with open(spec_path, "w", encoding="utf-8") as fh:
            json.dump(spec, fh)

        class A:
            fs = None
            bits = None
            channels = None
            max_mb = 32

        sig, _, segmap = build_sequence(spec_path, A())
        check("seq-length", sig.frames == MARKER_LEN + 100 + 50)
        check("seq-boundaries", int(sig.left[MARKER_LEN]) == full // 4
              and int(sig.left[MARKER_LEN + 99]) == full // 4
              and int(sig.left[-1]) == full // 4)
        starts = [entry["start_sample"] for entry in segmap]
        check("seq-segments", sum(entry["frames"] for entry in segmap) == sig.frames
              and starts == sorted(starts) and starts[0] == 0
              and segmap[-1]["start_sample"] + segmap[-1]["frames"] == sig.frames)
        sig.validate()

        repeat_spec = {
            "version": 1,
            "sample_rate": 48000,
            "bit_depth": 24,
            "channels": 1,
            "segments": [
                {"type": "dc", "samples": 10, "level": 0.25},
                {"type": "repeat", "count": 3,
                 "segment": {"type": "tone", "samples": 20, "freq": 1000, "amp": -6}},
                {"type": "silence", "samples": 5},
            ],
        }
        repeat_path = os.path.join(tmp, "repeat.json")
        with open(repeat_path, "w", encoding="utf-8") as fh:
            json.dump(repeat_spec, fh)
        sig2, _, segmap2 = build_sequence(repeat_path, A())
        expected_map = [(0, 10, None, None), (10, 20, 1, 0), (30, 20, 1, 1),
                        (50, 20, 1, 2), (70, 5, None, None)]
        actual_map = [(entry["start_sample"], entry["frames"],
                       entry.get("parent_index"), entry.get("iteration")) for entry in segmap2]
        check("seq-repeat-map", actual_map == expected_map and sig2.frames == 75
              and sum(entry["frames"] for entry in segmap2) == sig2.frames)

        ready_path = os.path.join(tmp, "ready.json")
        ready_payload = {
            "ready": True,
            "t_monotonic": 123.5,
            "t_wall": datetime.now(timezone.utc).isoformat(),
            "fs": 48000,
            "bits": 24,
            "channels": 2,
            "loop": True,
            "frames": 100,
            "sha256_payload": "a" * 64,
        }
        write_ready_file(ready_path, ready_payload)
        with open(ready_path, "r", encoding="utf-8") as fh:
            ready_back = json.load(fh)
        try:
            datetime.fromisoformat(ready_back["t_wall"])
            wall_ok = True
        except ValueError:
            wall_ok = False
        leftovers = [name for name in os.listdir(tmp) if name.endswith(".tmp")]
        check("ready-file", ready_back == ready_payload and wall_ok and not leftovers)

        base = bytes([0, 1, 2, 3, 4, 5])
        block_align = 6
        check("loop-gap-zero", build_loop_payload(base, 0, block_align) == base)
        gap_frames = int(round_away1(5.0 * 48000 / 1000.0))
        looped = build_loop_payload(base, gap_frames, block_align)
        check("loop-gap-exact", gap_frames == 240
              and len(looped) == len(base) + gap_frames * block_align
              and looped[:len(base)] == base
              and set(looped[len(base):]) == {0})

    report = base_report("selftest")
    report["ok"] = failures == 0
    report["checks"] = checks
    lines = ["%s: %s" % ("PASS" if check["ok"] else "FAIL", check["name"])
             + (" (%s)" % check["detail"] if check["detail"] else "") for check in checks]
    lines.append("RESULT: %s (%d checks, %d failed)"
                 % ("PASS" if failures == 0 else "FAIL", len(checks), failures))
    emit(args, report, lines)
    return EXIT_OK if failures == 0 else EXIT_CHECK


def add_output_args(parser, out_required=True):
    parser.add_argument("--out", required=out_required, help="output file")
    parser.add_argument("--format", choices=("wav", "raw", "hex"), default=None,
                        help="output format (inferred from extension otherwise)")
    parser.add_argument("--json", default=None, help="write JSON report ('-' for stdout)")
    parser.add_argument("--max-mb", type=float, default=512.0, help="memory cap for seq")
    parser.add_argument("--fs", type=int, default=None, help="sample rate (default 48000)")
    parser.add_argument("--bits", type=int, choices=(16, 24, 26, 32), default=None,
                        help="code width (default 24)")
    parser.add_argument("--channels", type=int, choices=(1, 2), default=None,
                        help="channels (default 2)")


def add_duration_args(parser):
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--dur", type=float, default=None, help="duration in seconds")
    group.add_argument("--samples", type=int, default=None, help="exact sample count")


def build_parser():
    parser = argparse.ArgumentParser(
        prog="siggen",
        description="Deterministic test-signal generator (file and WASAPI exclusive playback).",
        epilog="Examples:\n"
               "  siggen caps --device Reflex --probe\n"
               "  siggen dc --level 0.25 --fs 48000 --samples 96000 --out dc25.raw\n"
               "  siggen ramp --start -0.25 --end 0.25 --samples 9600 --out ramp.hex\n"
               "  siggen tone --wave sine --freq 997 --amp -3 --dur 10 --out t.wav\n"
               "  siggen seq --script seq.json --out seq.raw --json report.json\n"
               "  siggen play --script seq.json --device Reflex --loop\n",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", action="version", version="siggen " + VERSION)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_dev = sub.add_parser("devices", help="list output devices")
    p_dev.add_argument("--json", default=None)
    p_dev.set_defaults(func=cmd_devices)

    p_caps = sub.add_parser("caps", help="query exclusive-mode formats of a USB card")
    p_caps.add_argument("--device", default=None, help="device name substring or index")
    p_caps.add_argument("--channels", type=int, default=2, choices=(1, 2))
    p_caps.add_argument("--rates", default=None, help="comma list (default %s)" % (CAPS_RATES,))
    p_caps.add_argument("--bits-list", default=None, help="comma list (default 16,24,32)")
    p_caps.add_argument("--probe", action="store_true", help="open each accepted format once")
    p_caps.add_argument("--json", default=None)
    p_caps.set_defaults(func=cmd_caps)

    p_dc = sub.add_parser("dc", help="constant DC level")
    add_output_args(p_dc)
    add_duration_args(p_dc)
    p_dc.add_argument("--level", required=True, help="L[,R]; bare = fraction of FS, or 0.25fs/-3db/123lsb")
    p_dc.add_argument("--unit", choices=("frac", "db", "lsb"), default="frac",
                      help="unit for bare --level values")
    p_dc.add_argument("--antiphase", action="store_true", help="R = -L when only one level is given")
    p_dc.set_defaults(func=cmd_dc)

    p_ramp = sub.add_parser("ramp", help="exact integer ramp")
    add_output_args(p_ramp)
    add_duration_args(p_ramp)
    p_ramp.add_argument("--start", required=True, help="L[,R] start level")
    p_ramp.add_argument("--end", required=True, help="L[,R] end level")
    p_ramp.add_argument("--unit", choices=("frac", "db", "lsb"), default="frac")
    p_ramp.set_defaults(func=cmd_ramp)

    p_step = sub.add_parser("step", help="single step between two levels")
    add_output_args(p_step)
    add_duration_args(p_step)
    p_step.add_argument("--from", dest="from_level", required=True, help="L[,R] level before the step")
    p_step.add_argument("--to", dest="to_level", required=True, help="L[,R] level after the step")
    p_step.add_argument("--at", type=int, default=None, help="step position in samples (default middle)")
    p_step.add_argument("--unit", choices=("frac", "db", "lsb"), default="frac")
    p_step.set_defaults(func=cmd_step)

    p_tone = sub.add_parser("tone", help="sine/cos/square/triangle/saw")
    add_output_args(p_tone)
    add_duration_args(p_tone)
    p_tone.add_argument("--wave", choices=("sine", "cos", "square", "triangle", "saw"), default="sine")
    p_tone.add_argument("--freq", type=float, required=True)
    p_tone.add_argument("--amp", required=True, help="L[,R] in dBFS by default")
    p_tone.add_argument("--amp-unit", choices=("db", "lsb", "frac"), default="db")
    p_tone.add_argument("--phase", default="0", help="L[,R] phase in degrees")
    p_tone.add_argument("--duty", type=float, default=0.5,
                        help="square duty cycle, 0..1 (default 0.5)")
    p_tone.add_argument("--cycles", type=float, default=None, help="exact number of periods")
    p_tone.add_argument("--antiphase", action="store_true", help="R = -L when only one amp is given")
    p_tone.set_defaults(func=cmd_tone)

    p_mt = sub.add_parser("multitone", help="sum of sines")
    add_output_args(p_mt)
    add_duration_args(p_mt)
    p_mt.add_argument("--tones", required=True, help="'f:amp_db[:phase];f:amp_db[:phase];...'")
    p_mt.add_argument("--norm", choices=("none", "peak"), default="peak")
    p_mt.add_argument("--peak-db", type=float, default=-1.0)
    p_mt.set_defaults(func=cmd_multitone)

    p_arb = sub.add_parser("arbitrary", help="waveform from CSV (normalized -1..1)")
    add_output_args(p_arb)
    p_arb.add_argument("--csv", required=True)
    p_arb.add_argument("--samples", type=int, default=None)
    p_arb.add_argument("--interp", choices=("linear", "none"), default="linear")
    p_arb.add_argument("--norm", choices=("none", "peak"), default="peak")
    p_arb.add_argument("--peak-db", type=float, default=-1.0)
    p_arb.set_defaults(func=cmd_arbitrary)

    p_sil = sub.add_parser("silence", help="digital zero")
    add_output_args(p_sil)
    add_duration_args(p_sil)
    p_sil.set_defaults(func=cmd_silence)

    p_seq = sub.add_parser(
        "seq", help="render a sequence JSON",
        epilog="Schema v1: sample_rate, channels (1|2), bit_depth (16|24|26|32),\n"
               "segments[] with type marker|silence|dc|ramp|step|tone|multitone|arbitrary|repeat.\n"
               "Segments use 'samples', not seconds. Levels: bare = fraction of FS,\n"
               "suffixes _db / _lsb, side variants _l / _r (e.g. level_db_l, amp_lsb_r).\n"
               "tone: wave, freq, amp, phase, antiphase, duty. repeat: count + segment.\n"
               "See seq_example.json next to this script.",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    add_output_args(p_seq, out_required=False)
    p_seq.add_argument("--script", required=True)
    p_seq.set_defaults(func=cmd_seq)

    p_play = sub.add_parser("play", help="stream to a USB audio device (WASAPI exclusive)")
    p_play.add_argument("--script", default=None, help="sequence JSON to play")
    p_play.add_argument("--in", dest="input", default=None, help="WAV or raw file to play")
    p_play.add_argument("--device", default=None, help="device name substring or index")
    p_play.add_argument("--fs", type=int, default=None)
    p_play.add_argument("--bits", type=int, choices=(16, 24, 32), default=None)
    p_play.add_argument("--channels", type=int, choices=(1, 2), default=None)
    p_play.add_argument("--buffer-ms", type=float, default=8.0)
    p_play.add_argument("--loop", action="store_true")
    p_play.add_argument("--duration", type=float, default=None, help="stop after N s in loop mode")
    p_play.add_argument("--ready-file", default=None,
                        help="atomic JSON readiness marker written after stream start")
    p_play.add_argument("--loop-gap-ms", type=float, default=0.0,
                        help="digital silence between loop iterations, ms (default 0)")
    p_play.add_argument("--exclusive", dest="exclusive", action="store_true", default=True)
    p_play.add_argument("--shared", dest="exclusive", action="store_false")
    p_play.add_argument("--volume-ok", action="store_true", help="skip the 0 dB endpoint check")
    p_play.add_argument("--dry-run", action="store_true")
    p_play.add_argument("--json", default=None)
    p_play.add_argument("--max-mb", type=float, default=512.0)
    p_play.set_defaults(func=cmd_play)

    p_chk = sub.add_parser("check", help="measure a WAV/raw file and verify expectations")
    p_chk.add_argument("--in", dest="input", required=True)
    p_chk.add_argument("--fs", type=int, default=None)
    p_chk.add_argument("--bits", type=int, choices=(16, 24, 32), default=None)
    p_chk.add_argument("--channels", type=int, choices=(1, 2), default=None)
    p_chk.add_argument("--expect", action="append", default=None, help="key=value, e.g. dc_lsb=0")
    p_chk.add_argument("--tol", type=float, default=None)
    p_chk.add_argument("--json", default=None)
    p_chk.set_defaults(func=cmd_check)

    p_st = sub.add_parser("selftest", help="run internal generator checks")
    p_st.add_argument("--json", default=None)
    p_st.set_defaults(func=cmd_selftest)

    return parser


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except Fail as exc:
        print("error: %s" % exc, file=sys.stderr)
        return exc.code
    except (OSError, ValueError) as exc:
        print("error: %s" % exc, file=sys.stderr)
        return EXIT_USAGE
    except KeyboardInterrupt:
        print("interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
