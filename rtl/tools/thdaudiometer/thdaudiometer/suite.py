"""Suite execution: one item -> one row, one row -> one evidence file."""
import json
import math
import os
import shutil
import signal
import subprocess
import time

import numpy as np

from . import capture as capmod
from .decode import decode_capture, load_map, DecodeError
from .limits import (PASS, FAIL, WARN, SKIP, INVALID, ERROR, evaluate, worst,
                     limit_text, metric_value)
from .metrics import analyze_tone, channel_pair
from .response import summarize
from .srzip import load_srzip, SrError
from .stim import (StimError, load_source, compare_transparency,
                   build_sweep_seq, build_tone_seq, write_json)
from .report import ensure_dir


class SuiteError(Exception):
    pass


def load_suite(path):
    with open(path, "r", encoding="utf-8") as fh:
        suite = json.load(fh)
    if "items" not in suite or not isinstance(suite["items"], list):
        raise SuiteError("suite %s has no items[]" % path)
    suite["_dir"] = os.path.dirname(os.path.abspath(path))
    suite["_path"] = os.path.abspath(path)
    return suite


def _resolve(path, base):
    if not path:
        return path
    if os.path.isabs(path):
        return path
    return os.path.normpath(os.path.join(base or ".", path))


def resolve_capture(item, suite, out_dir=None):
    if item.get("capture"):
        base = suite.get("captures_dir") or (suite.get("_dir") or ".")
        return _resolve(item["capture"], base)
    if item.get("live"):
        if not out_dir:
            raise SuiteError("live item %s needs an output directory" % item.get("id"))
        return os.path.join(out_dir, "captures", "%s.sr" % item["id"])
    raise SuiteError("item %s has neither capture nor live stimulus" % item.get("id"))


def _map_for(item, suite):
    ref = item.get("map") or (suite.get("defaults") or {}).get("map")
    if not ref:
        raise SuiteError("no map for item %s" % item.get("id"))
    return load_map(ref)


def _active_region(x, fs, min_ms=5.0, settle_frac=0.05):
    """Longest non-silent run, trimmed at both ends. Keeps markers/guards out."""
    n = int(x.size)
    if n < 32:
        return 0, n
    win = max(8, int(round(fs * 0.001)))  # 1 ms
    if win >= n:
        win = max(8, n // 8)
    energy = np.convolve(np.abs(x.astype(np.float64)), np.ones(win), mode="same")
    # a tone at -60 dBFS still has a far larger envelope than digital silence
    peak = float(np.max(energy))
    if peak <= 0:
        return 0, n
    # Digital silence is exact zeros. A -60 dBFS tone next to a full-scale marker
    # is ~1e-3 of the marker, so a 2% peak threshold would silently skip the tone
    # and select the marker instead. Use a near-zero threshold.
    thresh = max(1.0, peak * 1e-6)
    mask = energy > thresh
    # longest run
    edges = np.flatnonzero(np.diff(np.concatenate(([0], mask.astype(np.int8), [0]))))
    best = (0, n)
    best_len = -1
    for a, b in zip(edges[0::2], edges[1::2]):
        if b - a > best_len:
            best, best_len = (int(a), int(b)), b - a
    a, b = best
    if (b - a) / float(fs) < min_ms / 1000.0:
        return 0, n
    trim = int((b - a) * settle_frac)
    return a + trim, b - trim


def _flag_health(cap, spec, window=None):
    flags = spec.flags or {}
    out = {}
    a, b = window or (0, cap.samples)
    for name, ch in flags.items():
        bit = cap.bit(int(ch))[a:b]
        frac = float(bit.mean()) if bit.size else 0.0
        out[name] = {"channel": int(ch), "high_fraction": round(frac, 6),
                     "all_one": bool(bit.size and np.all(bit == 1)),
                     "all_zero": bool(bit.size and np.all(bit == 0))}
    return out


def _primary_key(item, default):
    limits = item.get("limits") or {}
    for key in limits:
        return key
    return default


def _row(item, status, value=None, unit="", limit=None, reason="", metrics=None,
         evidence=None, decode=None, cond=None, ref=None):
    return {
        "id": item.get("id"),
        "type": item.get("type"),
        "title": item.get("title"),
        "cond": cond if cond is not None else item.get("cond", ""),
        "value": value, "unit": unit, "limit": limit, "status": status,
        "reason": reason, "metrics": metrics or {}, "evidence": evidence or {},
        "decode": decode or {}, "ref": ref,
        "baseline": None, "delta": None,
    }


def _evaluate_limits(item, flat, primary_default):
    limits = item.get("limits") or {}
    if not limits:
        key = primary_default
        if key and flat.get(key) is None:
            return SKIP, None, None, "metric %s is not observable" % key, key
        return PASS, flat.get(key), "", "", key
    statuses = []
    primary_key = None
    primary_value = None
    primary_limit = ""
    reasons = []
    warn_frac = float(item.get("warn_frac", 0.0))
    for key, spec in limits.items():
        value = metric_value(flat, key)
        status, margin, lo, hi = evaluate(value, spec, warn_frac=warn_frac)
        statuses.append(status)
        if primary_key is None:
            primary_key, primary_value, primary_limit = key, value, limit_text(spec)
        if status == FAIL:
            reasons.append("%s=%s outside %s" % (key, value, limit_text(spec)))
        elif status == SKIP:
            reasons.append("%s not observable" % key)
        elif status == WARN:
            reasons.append("%s close to limit" % key)
    status = worst(statuses)
    reason = "; ".join(reasons)
    return status, primary_value, primary_limit, reason, primary_key


def _tone_flat(metrics, gain_db=None):
    flat = dict(metrics)
    if gain_db is not None:
        flat["gain_db"] = gain_db
    fund = metrics.get("fund_dbfs")
    noise = metrics.get("noise_dbfs")
    if fund is not None and noise is not None:
        flat["dnr_db"] = fund - noise
    return flat


def _analyze_cutoff(item, suite, ctx, run_dir, spec):
    points = item.get("points") or []
    evidence = {"map": spec.name,
                "points": [{"freq": p.get("freq"), "capture": p.get("capture")}
                           for p in points]}
    if not points:
        return _row(item, INVALID, None, "", "", "cutoff item has no points[]", {},
                    evidence, cond=item.get("cond"))
    rows = []
    base_amp = None
    base_db = None
    base_stim = None
    fs = None
    stim_amp = (item.get("stim") or {}).get("amp_db", item.get("amp_db"))
    for p in points:
        p_item = dict(item)
        p_item["type"] = "response"
        p_item["capture"] = p.get("capture")
        p_item["freq"] = p.get("freq")
        p_item["limits"] = {}
        p_item["auto_window"] = item.get("auto_window", True)
        sub = analyze_item_offline(p_item, suite,
                                   resolve_capture(p_item, suite, run_dir), ctx, run_dir)
        fs = (sub.get("decode") or {}).get("lrck_hz") or fs
        db = (sub.get("metrics") or {}).get("fund_dbfs")
        amp = (sub.get("metrics") or {}).get("fund_lsb")
        if base_amp is None and amp:
            base_amp = amp
        if base_db is None and db is not None:
            base_db = db
            base_stim = stim_amp
        if db is not None and base_db is not None:
            corr = 0.0
            if stim_amp is not None and base_stim is not None:
                corr = float(stim_amp) - float(base_stim)
            rows.append({"freq_hz": p.get("freq"), "gain_db": db - base_db - corr})
    summary = summarize(rows, band_max_hz=(fs / 2.0) if fs else None,
                        passband=item.get("passband", [20.0, 20000.0]),
                        slope_band=item.get("slope_band"))
    flat = dict(summary)
    flat["gain_db"] = summary.get("edge_droop_db")
    limits = item.get("limits") or {}
    if summary.get("f_minus3db_hz") is None:
        reason = summary.get("f_minus3db_reason") or "no -3 dB crossing"
        if summary.get("non_monotonic"):
            first = summary["non_monotonic_points"][0]
            reason += ("; response rises %.2f dB from %g Hz to %g Hz"
                       % (first["to_db"] - first["from_db"], first["from_hz"], first["to_hz"]))
        row = _row(item, SKIP, None, "Hz",
                   limit_text(limits.get("f_minus3db_hz", [None, None])),
                   reason, flat, evidence, cond=item.get("cond"))
        row["metrics"]["points"] = rows
        return row
    status, value, limit, reason, key = _evaluate_limits(item, flat, "f_minus3db_hz")
    row = _row(item, status, value, "Hz", limit, reason, flat, evidence,
               cond=item.get("cond"))
    row["metrics"]["points"] = rows
    return row


def analyze_item_offline(item, suite, sr_path, ctx, run_dir):
    spec = _map_for(item, suite)
    if item.get("type") == "cutoff":
        return _analyze_cutoff(item, suite, ctx, run_dir, spec)
    cap = load_srzip(sr_path)
    res = decode_capture(cap, spec)
    data_bits = res.data_bits
    fs = res.lrck_hz
    window = None
    if item.get("window_ms") or item.get("window"):
        w = item.get("window") or {}
        start = int(round(float(w.get("start_ms", 0.0)) * fs / 1000.0))
        length = int(round(float(w.get("length_ms", 50.0)) * fs / 1000.0))
        start = max(0, min(start, res.frames - 1))
        window = (start, min(res.frames, start + length))
    elif item.get("auto_window", True):
        window = _active_region(res.left, fs)
    a, b = window or (0, res.frames)
    left = res.left[a:b]
    right = res.right[a:b]
    if left.size < 64:
        raise SuiteError("analysis window has only %d frames" % left.size)

    evidence = {"sr": os.path.abspath(sr_path), "map": spec.name,
                "window_frames": [int(a), int(b)], "fs": fs,
                "slot_bits": res.slot_bits, "data_bits": data_bits}
    decode_summary = res.summary()
    item_type = item.get("type")

    if item_type == "health":
        flags = _flag_health(cap, spec, (0, cap.samples))
        bad = []
        want_one = item.get("all_one", [])
        want_zero = item.get("all_zero", [])
        for name in want_one:
            if name not in flags or not flags[name]["all_one"]:
                bad.append(name)
        for name in want_zero:
            if name not in flags or not flags[name]["all_zero"]:
                bad.append(name)
        flat = {"flags_bad": len(bad), "flags": flags}
        limits = item.get("limits") or {"flags_bad": {"max": 0}}
        check_item = dict(item)
        check_item["limits"] = limits
        status, value, limit, reason, key = _evaluate_limits(check_item, flat, "flags_bad")
        if bad and status == PASS:
            status = FAIL
            reason = "flags violated: %s" % ", ".join(bad)
        return _row(item, status, value, "count", limit, reason, flat, evidence,
                    decode_summary, cond=item.get("cond") or "flags")

    if item_type == "transparency":
        stim = item.get("stim") or {}
        src_path = _resolve(stim.get("path"), suite.get("_dir"))
        if not src_path or not os.path.isfile(src_path):
            return _row(item, INVALID, None, "", "", "source file missing", {}, evidence,
                        decode_summary, cond=item.get("cond"))
        source = load_source(src_path, bits=stim.get("bits"), fs=stim.get("fs"),
                             channels=stim.get("channels"))
        if source.bits != data_bits:
            return _row(item, INVALID, None, "", "",
                        "source is %d-bit but decoded word is %d-bit; compare scales differ"
                        % (source.bits, data_bits), {"source_bits": source.bits}, evidence,
                        decode_summary, cond=item.get("cond"))
        cmp_res = compare_transparency(res, source)
        flat = dict(cmp_res)
        default_key = "mismatch_count"
        status, value, limit, reason, key = _evaluate_limits(item, flat, default_key)
        unit = "frames" if "count" in (key or "") else "LSB"
        return _row(item, status, value, unit, limit, reason, flat,
                    {**evidence, "source": os.path.abspath(src_path)},
                    decode_summary, cond=item.get("cond") or "bit-exact")

    f_hint = item.get("freq")
    if f_hint is None:
        stim = item.get("stim") or {}
        f_hint = stim.get("freq")
    if f_hint is None:
        return _row(item, INVALID, None, "", "", "item has no freq", {}, evidence,
                    decode_summary, cond=item.get("cond"))
    f_hint = float(f_hint)
    ref = item.get("ref")
    ref_info = ctx.get("refs", {}).get(ref) if ref else None
    stim_amp = (item.get("stim") or {}).get("amp_db", item.get("amp_db"))

    if item_type == "channels":
        pair = channel_pair(left, right, fs, data_bits, f_hint,
                            harmonics=int(item.get("harmonics", 10)))
        left_m = pair["left"]
        flat = dict(pair)
        for key in ("fund_lsb", "fund_dbfs", "thd_dbc", "thd_percent", "thdn_dbc",
                    "snr_db", "sinad_db", "noise_dbfs"):
            flat[key] = left_m.get(key)
        for hrow in left_m.get("harmonics", []):
            flat["h%d_dbc" % hrow["h"]] = hrow.get("dbc")
        drive = ((item.get("stim") or {}).get("drive") or item.get("drive") or "both").upper()
        flat["drive"] = drive
        if drive == "L":
            flat["xtalk_db"] = pair.get("xtalk_lr_db")
        elif drive == "R":
            flat["xtalk_db"] = pair.get("xtalk_rl_db")
        else:
            flat["xtalk_db"] = None
        default = "pair_skew_samples" if "pair_skew_samples" in (item.get("limits") or {}) \
            else ("xtalk_db" if drive in ("L", "R") else "gain_lr_db")
        status, value, limit, reason, key = _evaluate_limits(item, flat, default)
        unit = "samples" if key == "pair_skew_samples" else "dB"
        cond = item.get("cond") or ("%g Hz" % f_hint)
        return _row(item, status, value, unit, limit, reason, flat, evidence,
                    decode_summary, cond=cond, ref=ref)

    m = analyze_tone(left, fs, data_bits, f_hint=f_hint,
                     harmonics=int(item.get("harmonics", 10)))
    gain_db = None
    level_correction_db = 0.0
    if ref_info and ref_info.get("fund_lsb"):
        if stim_amp is not None and ref_info.get("stim_amp_db") is not None:
            level_correction_db = float(stim_amp) - float(ref_info["stim_amp_db"])
        gain_db = (m.fund_dbfs - ref_info["fund_dbfs"]) - level_correction_db
    elif item.get("ref") and not ref_info:
        return _row(item, INVALID, None, "", "", "reference item %r not available" % item.get("ref"),
                    m.as_dict(), evidence, decode_summary, cond=item.get("cond"), ref=ref)
    ref_entry = {"fund_lsb": m.fund_lsb, "fund_dbfs": m.fund_dbfs,
                 "freq_hz": m.freq_hz, "stim_amp_db": stim_amp}
    if item_type in ("level", "response", "distortion", "noise"):
        ctx["refs"][item["id"]] = ref_entry

    flat = _tone_flat(m.as_dict(), gain_db)
    flat["stim_amp_db"] = stim_amp
    flat["level_correction_db"] = level_correction_db
    if item_type == "distortion":
        default = "thd_dbc" if m.thd_dbc is not None else "thdn_dbc"
        unit = "dBc"
    elif item_type == "noise":
        default = "dnr_db"
        unit = "dB"
    elif item_type == "response":
        default = "gain_db"
        unit = "dB"
    else:
        default = "gain_db" if ref_info else "fund_dbfs"
        unit = "dB" if ref_info else "dBFS"
    status, value, limit, reason, key = _evaluate_limits(item, flat, default)
    if item_type == "response" and gain_db is None and status == PASS:
        status, reason = SKIP, "gain needs a reference item"
    cond = item.get("cond") or ("%g Hz" % f_hint)
    return _row(item, status, value, unit, limit, reason, flat, evidence,
                decode_summary, cond=cond, ref=ref)


def _build_live_seq(item, out_dir, fs, bits, channels):
    stim = item.get("stim") or {}
    wave = stim.get("wave", "tone")
    freq = item.get("freq") or stim.get("freq", 1000.0)
    amp = stim.get("amp_db", item.get("amp_db", -6.0))
    tone_ms = float(stim.get("tone_ms", 60.0))
    guard_ms = float(stim.get("guard_ms", 10.0))
    if wave == "dc":
        seq = {
            "version": 1, "sample_rate": int(fs), "channels": int(channels),
            "bit_depth": int(bits), "segments": [
                {"type": "marker", "samples": 64},
                {"type": "silence", "samples": int(fs * guard_ms / 1000)},
                {"type": "dc", "samples": int(fs * tone_ms / 1000),
                 "level": stim.get("level", "0.25fs"),
                 "level_r": stim.get("level_r", stim.get("level", "0.25fs"))},
                {"type": "silence", "samples": int(fs * 5 / 1000)},
            ]}
    elif wave == "ramp":
        seq = {
            "version": 1, "sample_rate": int(fs), "channels": int(channels),
            "bit_depth": int(bits), "segments": [
                {"type": "marker", "samples": 64},
                {"type": "silence", "samples": int(fs * guard_ms / 1000)},
                {"type": "ramp", "samples": int(fs * tone_ms / 1000),
                 "start": stim.get("start", "-0.5fs"),
                 "end": stim.get("end", "0.5fs")},
                {"type": "silence", "samples": int(fs * 5 / 1000)},
            ]}
    else:
        seq = build_tone_seq(freq, fs, bits, channels=channels, amp_db=amp,
                             tone_ms=tone_ms, guard_ms=guard_ms)
    drive = stim.get("drive", "both")
    if drive in ("L", "R"):
        tone = [s for s in seq["segments"] if s.get("type") == "tone"]
        for s in tone:
            if drive == "L":
                s["amp_lsb_r"] = 0
            else:
                s["amp_lsb_l"] = 0
    if stim.get("antiphase"):
        for s in seq["segments"]:
            if s.get("type") == "tone":
                s["phase_r"] = 180
    if stim.get("phase") is not None:
        for s in seq["segments"]:
            if s.get("type") == "tone":
                s["phase"] = stim["phase"]
    path = os.path.join(out_dir, "stim", "%s.seq.json" % item["id"])
    ensure_dir(os.path.dirname(path))
    write_json(path, seq)
    return path


def run_live(item, suite, out_dir, device=None):
    d = suite.get("defaults") or {}
    fs = int(item.get("fs") or d.get("fs") or 48000)
    bits = int(item.get("bits") or d.get("bits") or 24)
    channels = int(item.get("channels") or d.get("channels") or 2)
    if item.get("stim", {}).get("source"):
        stim_arg = ["--in", _resolve(item["stim"]["source"], suite.get("_dir"))]
        seq_path = None
        fs = int(item.get("stim", {}).get("fs") or fs)
        bits = int(item.get("stim", {}).get("bits") or bits)
        channels = int(item.get("stim", {}).get("channels") or channels)
    else:
        seq_path = _build_live_seq(item, out_dir, fs, bits, channels)
        stim_arg = ["--script", seq_path]
    map_spec = _map_for(item, suite)
    bck = fs * (map_spec.slot_bits or (map_spec.data_bits + map_spec.msb_offset)) * channels
    rate = capmod.pick_rate(bck, preferred=d.get("la_rate"))
    la_channels = int(item.get("la_channels") or d.get("la_channels") or 16)
    samples = int(item.get("la_samples") or d.get("la_samples") or
                  min(capmod.sample_budget(la_channels),
                      rate * float(item.get("capture_ms", 40.0)) / 1000.0))
    sr_path = resolve_capture(item, suite, out_dir)
    ensure_dir(os.path.dirname(sr_path))
    siggen = capmod.siggen_path()
    if not siggen:
        raise SuiteError("siggen.py not found")
    play_json = os.path.join(out_dir, "stim", "%s.play.json" % item["id"])
    settle_ms = float(item.get("settle_ms", d.get("settle_ms", 700.0)))
    capture_ms = float(item.get("capture_ms", 40.0))
    duration = float(item.get("play_duration_s") or
                     (settle_ms + capture_ms) / 1000.0 + 1.0)
    cmd = [capmod.python_exe(), siggen, "play"] + stim_arg + [
        "--device", device or d.get("device") or "REFLEX",
        "--loop", "--duration", str(duration), "--json", play_json]
    play = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    play_report = None
    try:
        time.sleep(settle_ms / 1000.0)
        if play.poll() is not None:
            err = (play.stderr.read() if play.stderr else "").strip()
            raise SuiteError("playback exited early: %s" % err)
        info = capmod.capture(sr_path, rate, channels=la_channels, samples=samples,
                              threshold=d.get("threshold", "1.7-1.7"))
        # let siggen finish so its JSON report (underruns, status_log) is written
        try:
            play.wait(timeout=max(1.0, duration - settle_ms / 1000.0 + 2.0))
        except subprocess.TimeoutExpired:
            play.terminate()
        if os.path.isfile(play_json):
            try:
                with open(play_json, "r", encoding="utf-8") as fh:
                    play_report = json.load(fh)
            except (OSError, ValueError):
                play_report = None
        capmod.write_sidecar(sr_path, info, {"item": item.get("id"),
                                             "map": map_spec.name,
                                             "seq": seq_path,
                                             "play_json": play_json,
                                             "play": play_report})
    finally:
        if play.poll() is None:
            try:
                play.terminate()
                play.wait(timeout=3)
            except Exception:
                play.kill()
    return sr_path


def run_item(item, suite, out_dir, ctx, device=None):
    if item.get("type") == "cutoff":
        return analyze_item_offline(item, suite, None, ctx, out_dir)
    resume = bool(ctx.get("resume"))
    sr_path = resolve_capture(item, suite, out_dir)
    if item.get("live") and not ((resume or item.get("reuse_capture"))
                                 and os.path.isfile(sr_path)):
        sr_path = run_live(item, suite, out_dir, device=device)
    if not os.path.isfile(sr_path):
        return _row(item, ERROR, None, "", "", "capture file not found: %s" % sr_path,
                    {}, {"sr": sr_path}, cond=item.get("cond"))
    return analyze_item_offline(item, suite, sr_path, ctx, out_dir)


def run_suite(suite, out_dir, only=None, resume=False, dry_run=False,
              device=None, baseline=None):
    ensure_dir(out_dir)
    ensure_dir(os.path.join(out_dir, "captures"))
    ensure_dir(os.path.join(out_dir, "stim"))
    items = suite["items"]
    if only:
        wanted = set(only)
        # a dependent item needs its reference, even when --only lists just the child
        by_id = {it.get("id"): it for it in items}
        changed = True
        while changed:
            changed = False
            for item_id in list(wanted):
                ref = (by_id.get(item_id) or {}).get("ref")
                if ref and ref not in wanted:
                    wanted.add(ref)
                    changed = True
        items = [it for it in items if it.get("id") in wanted]
    ctx = {"refs": {}, "resume": bool(resume)}
    rows = []
    for item in items:
        if dry_run:
            plan = _plan_item(item, suite, out_dir)
            rows.append(_row(item, SKIP, None, "", "", "dry run", plan,
                             {"sr": resolve_capture(item, suite, out_dir) if (item.get("capture") or item.get("live")) else None},
                             cond=item.get("cond")))
            continue
        try:
            row = run_item(item, suite, out_dir, ctx, device=device)
        except (SuiteError, DecodeError, SrError, StimError, capmod.CaptureError,
                ValueError, OSError) as exc:
            code = getattr(exc, "code", None)
            row = _row(item, ERROR, None, "", "", str(exc), {}, {"sr": None},
                       cond=item.get("cond"))
        except Exception as exc:  # keep the suite running, but make it visible
            row = _row(item, ERROR, None, "", "", "%s: %s" % (type(exc).__name__, exc),
                       {}, {"sr": None}, cond=item.get("cond"))
        rows.append(row)
    if baseline:
        base_path = os.path.join(baseline, "results.json") if os.path.isdir(baseline) else baseline
        if os.path.isfile(base_path):
            with open(base_path, "r", encoding="utf-8") as fh:
                base = {r["id"]: r for r in json.load(fh).get("items", [])}
            for row in rows:
                old = base.get(row["id"])
                if old and isinstance(old.get("value"), (int, float)) and \
                        isinstance(row.get("value"), (int, float)):
                    row["delta"] = row["value"] - old["value"]
                    row["baseline"] = old["value"]
    return rows


def _plan_item(item, suite, out_dir):
    try:
        spec = _map_for(item, suite)
    except Exception:
        spec = None
    d = suite.get("defaults") or {}
    fs = item.get("fs") or d.get("fs") or 48000
    bck = fs * ((spec.slot_bits if spec and spec.slot_bits else
                 ((spec.data_bits + spec.msb_offset) if spec else 32)) *
                (spec.channels if spec else 2))
    rate = None
    try:
        rate = capmod.pick_rate(bck, preferred=d.get("la_rate"))
    except Exception:
        pass
    settle_ms = float(item.get("settle_ms") or d.get("settle_ms") or 700.0)
    capture_ms = float(item.get("capture_ms") or 40.0)
    return {
        "would_capture": bool(item.get("live")),
        "fs": fs,
        "bck_hz_estimate": bck,
        "la_rate": rate,
        "capture": resolve_capture(item, suite, out_dir) if (item.get("capture") or item.get("live")) else None,
        "estimated_s": round((settle_ms + capture_ms + 1000.0) / 1000.0
                             if item.get("live") else 0.05, 3),
    }
