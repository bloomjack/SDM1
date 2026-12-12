"""Offline self-tests: synthetic srzip -> decode -> metrics -> suite."""
import json
import math
import os
import tempfile
import zipfile

import numpy as np

from .decode import MapSpec, decode_capture, marker_codes, find_marker
from .limits import PASS, FAIL, WARN, SKIP, evaluate
from .metrics import analyze_tone, channel_pair
from .response import summarize
from .srzip import load_srzip, parse_rate
from .stim import Source, compare_transparency
from .suite import _active_region, run_suite


def _write_srzip(path, left, right, fs, slot=32, data_bits=24, msb_offset=1, spb=8):
    """Write a synthetic Philips-I2S capture at 8 LA samples per BCK."""
    left = np.asarray(left, dtype=np.int64)
    right = np.asarray(right, dtype=np.int64)
    if left.size != right.size:
        raise ValueError("channel lengths differ")
    n = left.size
    per_frame = slot * 2 * spb
    pre = slot * spb          # one right-half pre-roll so the first left frame is complete
    total = pre + n * per_frame
    bck = np.zeros(total, dtype=np.uint16)
    lrck = np.zeros(total, dtype=np.uint16)
    din = np.zeros(total, dtype=np.uint16)
    half = spb // 2

    def bit_of(word, p):
        if p < msb_offset or p >= msb_offset + data_bits:
            return 0
        shift = data_bits - 1 - (p - msb_offset)
        return (int(word) >> shift) & 1

    # pre-roll: LRCK high (right slot), BCK running, data zero
    for idx in range(0, pre, spb):
        bck[idx:idx + half] = 1
        lrck[idx:idx + spb] = 1
    for i in range(n):
        base = pre + i * per_frame
        for ch, word in ((0, left[i]), (1, right[i])):
            half_base = base + ch * slot * spb
            for p in range(slot):
                idx = half_base + p * spb
                bck[idx:idx + half] = 1
                lrck[idx:idx + spb] = 0 if ch == 0 else 1
                din[idx:idx + spb] = bit_of(word, p)

    packed = (bck | (lrck << 1) | (din << 2)).astype("<u2")
    probes = 16
    meta = ["[global]", "sigrok version=0.6.0", "", "[device 1]",
            "capturefile=logic-1", "total probes=%d" % probes,
            "samplerate=%.6f MHz" % (fs * slot * 2 * spb / 1e6), "total analog=0"]
    meta += ["probe%d=D%d" % (i + 1, i) for i in range(probes)]
    meta += ["unitsize=2", ""]
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("metadata", "\n".join(meta))
        zf.writestr("logic-1-1", packed.tobytes())
    return path


def _check(checks, name, ok, detail=""):
    checks.append({"name": name, "pass": bool(ok), "detail": detail})


def run_selftest(verbose=False):
    checks = []
    tmp = tempfile.mkdtemp(prefix="thd_selftest_")

    # 1. metadata rate parsing
    try:
        ok = (parse_rate("50 MHz") == 50e6 and parse_rate("24.576 MHz") == 24.576e6
              and parse_rate("1 GHz") == 1e9 and parse_rate("500 kHz") == 500e3)
        _check(checks, "metadata rate parsing", ok)
    except Exception as exc:
        _check(checks, "metadata rate parsing", False, str(exc))

    # 2. marker generator is deterministic and matches the LFSR
    mk = marker_codes(64, 24)
    _check(checks, "marker deterministic", np.array_equal(mk, marker_codes(64, 24))
           and mk.size == 64 and int(np.max(np.abs(mk))) == (1 << 23) - 1)

    spec = MapSpec(name="synth", bck=0, lrck=1, din=2, data_bits=24,
                   msb_offset=1, slot_bits=32, channels=2)
    map_path = os.path.join(tmp, "synth_map.json")
    with open(map_path, "w", encoding="utf-8") as fh:
        json.dump({"name": "synth", "bck": 0, "lrck": 1, "din": 2,
                   "data_bits": 24, "msb_offset": 1, "slot_bits": 32,
                   "channels": 2}, fh)

    fs = 48000
    n = 256

    # 3. DC exact
    dc = 1234567
    p = os.path.join(tmp, "dc.sr")
    _write_srzip(p, np.full(n, dc), np.full(n, -dc), fs)
    cap = load_srzip(p)
    res = decode_capture(cap, spec)
    ok = (res.frames_kept == n and np.all(res.left == dc) and np.all(res.right == -dc)
          and res.bit_disagreements == 0 and res.slot_bits == 32)
    _check(checks, "srzip decode DC bit-exact", ok,
           "frames=%d left=%s" % (res.frames_kept, res.left[:2].tolist()))

    # 4. ramp exact
    ramp = np.arange(n, dtype=np.int64) * 1000 - 100000
    p = os.path.join(tmp, "ramp.sr")
    _write_srzip(p, ramp, -ramp, fs)
    res = decode_capture(load_srzip(p), spec)
    ok = res.frames_kept == n and np.array_equal(res.left, ramp)
    _check(checks, "srzip decode ramp bit-exact", ok,
           "first diff %s" % np.flatnonzero(res.left != ramp)[:5].tolist())

    # 5. marker find + tone decode
    mk = marker_codes(64, 24)
    tone = np.round(0.2 * (1 << 23) * np.sin(2 * np.pi * 997 * np.arange(128) / fs)).astype(np.int64)
    left = np.concatenate([mk, tone])
    right = np.concatenate([-mk, tone])
    p = os.path.join(tmp, "marker.sr")
    _write_srzip(p, left, right, fs)
    res = decode_capture(load_srzip(p), spec)
    idx, match = find_marker(res.left, 24)
    ok = res.frames_kept == left.size and idx == 0 and match == 64 and np.array_equal(res.left, left)
    _check(checks, "marker find + payload exact", ok,
           "idx=%d match=%d frames=%d" % (idx, match, res.frames_kept))

    # 6. transparency compares exact
    src = Source(path="memory", fs=fs, bits=24, channels=2, left=left, right=right)
    tr = compare_transparency(res, src)
    _check(checks, "transparency bit-exact", tr["exact"] and tr["mismatch_count"] == 0,
           "max=%d compared=%d" % (tr["mismatch_lsb_max"], tr["compared_frames"]))

    # 7. THD: inject H2/H3 at known levels
    n = 4096
    fs = 48000
    f0 = 997.0
    amp = 0.25 * (1 << 23)
    t = np.arange(n) / fs
    h2 = amp * 10 ** (-80 / 20.0)
    h3 = amp * 10 ** (-90 / 20.0)
    x = np.round(amp * np.sin(2 * np.pi * f0 * t)
                 + h2 * np.sin(2 * np.pi * 2 * f0 * t + 0.4)
                 + h3 * np.sin(2 * np.pi * 3 * f0 * t + 1.1)).astype(np.int64)
    m = analyze_tone(x, fs, 24, f_hint=f0, harmonics=10, max_spurs=0)
    h2m = next((h for h in m.harmonics if h["h"] == 2), {})
    h3m = next((h for h in m.harmonics if h["h"] == 3), {})
    ok = (h2m.get("dbc") is not None and abs(h2m["dbc"] + 80) < 1.5
          and h3m.get("dbc") is not None and abs(h3m["dbc"] + 90) < 1.5
          and m.thd_dbc is not None and abs(m.thd_dbc + 79.1) < 1.5)
    _check(checks, "THD/H2/H3 recovery", ok,
           "h2=%s h3=%s thd=%s" % (h2m.get("dbc"), h3m.get("dbc"), m.thd_dbc))

    # 8. L/R polarity and skew
    xl = np.round(amp * np.sin(2 * np.pi * f0 * t)).astype(np.int64)
    pair = channel_pair(xl, -xl, fs, 24, f0, harmonics=3)
    ok = (pair["polarity"] == "inverted" and abs(pair["pair_skew_samples"] or 0) < 0.01
          and abs(pair["gain_lr_db"] or 0) < 0.01)
    _check(checks, "L/R polarity and pair skew", ok,
           "polarity=%s skew=%s gain=%s" % (pair["polarity"], pair["pair_skew_samples"],
                                           pair["gain_lr_db"]))

    # 9. response aggregation on a 2nd-order Butterworth
    fc = 4000.0
    pts = []
    for f in (1000, 2000, 4000, 8000, 16000, 20000, 30000, 40000):
        g = -10 * math.log10(1 + (f / fc) ** 4)
        pts.append({"freq_hz": f, "gain_db": g})
    ref = pts[0]["gain_db"]
    for p in pts:
        p["gain_db"] -= ref
    s = summarize(pts, band_max_hz=48000, passband=(20, 20000),
                  slope_band=(16000, 40000))
    ok = (s["f_minus3db_hz"] is not None and abs(s["f_minus3db_hz"] - fc) < 0.03 * fc
          and s["slope_db_per_oct"] is not None and abs(s["slope_db_per_oct"] + 12) < 1.5)
    _check(checks, "response -3 dB and slope", ok,
           "f3=%s slope=%s r2=%s" % (s["f_minus3db_hz"], s["slope_db_per_oct"], s["slope_r2"]))

    # 10. limits semantics
    ok = (evaluate(5, [0, 10])[0] == PASS and evaluate(11, [0, 10])[0] == FAIL
          and evaluate(9.5, [0, 10], warn_frac=0.2)[0] == WARN
          and evaluate(9.5, [0, 10])[0] == PASS
          and evaluate(None, [0, 10])[0] == SKIP
          and evaluate(None, [1, 2])[0] == SKIP)
    _check(checks, "limits PASS/FAIL/WARN/SKIP", ok)

    # 11. active window finds the tone between silences
    x = np.concatenate([np.zeros(100, dtype=np.int64),
                        np.round(amp * np.sin(2 * np.pi * 1000 * np.arange(400) / fs)).astype(np.int64),
                        np.zeros(100, dtype=np.int64)])
    a, b = _active_region(x, fs)
    ok = 90 <= a <= 150 and 450 <= b <= 530 and (b - a) > 300
    _check(checks, "active window between silences", ok, "window %d..%d" % (a, b))

    # 12. low-level tone next to a full-scale marker must not be skipped
    low = np.round(0.001 * amp * np.sin(2 * np.pi * 1000 * np.arange(400) / fs)).astype(np.int64)
    x = np.concatenate([mk, np.zeros(100, dtype=np.int64), low, np.zeros(100, dtype=np.int64)])
    a, b = _active_region(x, fs)
    ok = 120 <= a <= 200 and 480 <= b <= 600 and (b - a) > 300
    _check(checks, "low-level tone vs marker window", ok, "window %d..%d" % (a, b))

    # 13. end-to-end suite on synthetic captures
    try:
        n = 512
        t = np.arange(n) / fs
        a1 = np.round(0.25 * (1 << 23) * np.sin(2 * np.pi * 1000 * t)).astype(np.int64)
        a2 = np.round(0.25 * (1 << 23) * 10 ** (-0.2 / 20.0)
                      * np.sin(2 * np.pi * 10000 * t)).astype(np.int64)
        p1 = os.path.join(tmp, "ref.sr")
        p2 = os.path.join(tmp, "droop.sr")
        _write_srzip(p1, a1, a1, fs)
        _write_srzip(p2, a2, a2, fs)
        suite = {
            "version": 1, "suite": "selftest", "captures_dir": tmp,
            "defaults": {"map": map_path},
            "items": [
                {"id": "ref", "type": "level", "capture": "ref.sr", "freq": 1000,
                 "limits": {"fund_dbfs": [-30, 0]}},
                {"id": "droop", "type": "response", "capture": "droop.sr",
                 "freq": 10000, "ref": "ref", "limits": {"gain_db": [-0.5, 0.1]}},
            ],
        }
        rows = run_suite(suite, os.path.join(tmp, "run"))
        droop = next(r for r in rows if r["id"] == "droop")
        ok = (all(r["status"] == PASS for r in rows)
              and droop["value"] is not None and abs(droop["value"] + 0.2) < 0.03)
        _check(checks, "suite end-to-end PASS", ok,
               "statuses=%s droop=%s" % ([r["status"] for r in rows], droop.get("value")))

        suite["items"][1]["limits"] = {"gain_db": [-1.5, -1.0]}
        rows = run_suite(suite, os.path.join(tmp, "run2"))
        droop = next(r for r in rows if r["id"] == "droop")
        _check(checks, "suite end-to-end FAIL", droop["status"] == FAIL,
               "status=%s value=%s" % (droop["status"], droop.get("value")))
    except Exception as exc:
        _check(checks, "suite end-to-end", False, "%s: %s" % (type(exc).__name__, exc))

    failures = [c for c in checks if not c["pass"]]
    return {
        "tool": "thdaudiometer",
        "result": "PASS" if not failures else "FAIL",
        "checks": checks,
        "failed": [c["name"] for c in failures],
        "temp_dir": tmp,
    }
