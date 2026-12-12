"""Command line interface for thdaudiometer."""
import argparse
import json
import os
import sys

from . import __version__
from . import capture as capmod
from .decode import load_map, decode_capture, DecodeError
from .limits import FAIL, ERROR, PASS, SKIP
from .metrics import analyze_tone, channel_pair, basic_level
from .report import (ensure_dir, format_table, status_counts, write_results,
                     compare_rows, fmt_value, utc_now, stamp)
from .srzip import load_srzip, SrError
from .stim import (StimError, load_source, compare_transparency,
                   build_sweep_seq, write_json)
from .suite import (SuiteError, load_suite, run_suite, _active_region,
                    _map_for, resolve_capture)

EXIT_OK = 0
EXIT_USAGE = 2
EXIT_DEVICE = 3
EXIT_CAPTURE = 4
EXIT_CHECK = 5
EXIT_FORMAT = 6
EXIT_DATA = 7


class Fail(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def _emit(obj, path):
    text = json.dumps(obj, ensure_ascii=False, indent=2)
    if path == "-":
        sys.stdout.write(text + "\n")
    elif path:
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text + "\n")


def _log(message):
    print(message, file=sys.stderr)


def _json_flag(args):
    return getattr(args, "json", None)


def _parse_list(text, cast):
    return [cast(x.strip()) for x in str(text).split(",") if x.strip()]


def _decode(args):
    spec = load_map(args.map)
    cap = load_srzip(args.capture)
    res = decode_capture(cap, spec)
    return cap, spec, res


def cmd_doctor(args):
    info = capmod.doctor(scan=args.scan)
    _emit(info, _json_flag(args))
    if _json_flag(args) != "-":
        print(json.dumps(info, ensure_ascii=False, indent=2))
    return EXIT_OK if info["ready"] else EXIT_DEVICE


def _compact_tone(m):
    keys = ("freq_hz", "fund_dbfs", "fund_lsb", "dc_lsb", "thd_dbc", "thdn_dbc",
            "snr_db", "sinad_db", "noise_dbfs", "harm_floor_dbc")
    return {k: m.get(k) for k in keys}


def cmd_analyze(args):
    cap, spec, res = _decode(args)
    fs = res.lrck_hz
    if args.window_start_ms is not None:
        start = int(round(args.window_start_ms * fs / 1000.0))
        length = int(round((args.window_length_ms or 50.0) * fs / 1000.0))
        a, b = start, min(res.frames, start + length)
    elif args.no_auto_window:
        a, b = 0, res.frames
    else:
        a, b = _active_region(res.left, fs)
    left = res.left[a:b]
    right = res.right[a:b]
    out = {
        "tool": "thdaudiometer",
        "version": __version__,
        "capture": os.path.abspath(args.capture),
        "map": spec.name,
        "decode": res.summary(),
        "window": {"start": int(a), "stop": int(b), "frames": int(b - a),
                   "ms": round((b - a) / fs * 1000.0, 3) if fs else None},
    }
    if args.freq:
        m = analyze_tone(left, fs, res.data_bits, f_hint=args.freq,
                         harmonics=args.harmonics, max_spurs=args.spurs)
        out["metrics"] = m.as_dict()
        if res.channels == 2:
            pair = channel_pair(left, right, fs, res.data_bits,
                                args.freq, harmonics=args.harmonics)
            out["channels"] = {
                "left": _compact_tone(pair["left"]),
                "right": _compact_tone(pair["right"]),
                "gain_lr_db": pair["gain_lr_db"],
                "phase_deg": pair["phase_deg"],
                "polarity": pair["polarity"],
                "pair_skew_samples": pair["pair_skew_samples"],
                "level_diff_lr_db": pair["gain_lr_db"],
                "note": "xtalk needs a one-channel-only stimulus; level_diff is "
                        "valid for any stimulus",
            }
    else:
        out["level"] = {"left": basic_level(left, res.data_bits),
                        "right": basic_level(right, res.data_bits) if res.channels == 2 else None}
    if args.stim:
        source = load_source(args.stim, bits=args.stim_bits, fs=args.stim_fs,
                             channels=args.stim_channels)
        out["transparency"] = compare_transparency(res, source)
    _emit(out, _json_flag(args))
    if _json_flag(args) != "-":
        print(_analyze_text(out, args))
    return EXIT_OK


def _analyze_text(out, args):
    lines = []
    d = out["decode"]
    w = out["window"]
    lines.append("capture: %s" % out["capture"])
    lines.append("map: %s  frames: %d  fs: %.3f Hz (ppm %s)  slot %d  data %d  disagreements %d"
                 % (out["map"], d["frames_kept"], d["lrck_hz"],
                    d["fs_ppm_vs_standard"], d["slot_bits"], d["data_bits"],
                    d["bit_disagreements"]))
    lines.append("window: frames %d..%d (%.3f ms)" % (w["start"], w["stop"], w["ms"] or 0.0))
    m = out.get("metrics")
    if not m and out.get("level"):
        for name in ("left", "right"):
            lv = out["level"].get(name)
            if lv:
                lines.append("%s: DC %.1f LSB (%.2f dBFS)  rms %.2f dBFS  ac rms %s  "
                             "peak %.2f dBFS  min/max %d/%d  clipped %d"
                             % (name.upper(), lv["dc_lsb"], lv["dc_dbfs"] or 0.0,
                                lv["rms_dbfs"] if lv["rms_dbfs"] is not None else -999.0,
                                ("%.2f dBFS" % lv["rms_ac_dbfs"])
                                if lv.get("rms_ac_dbfs") is not None else "n/a",
                                lv["peak_dbfs"] if lv["peak_dbfs"] is not None else -999.0,
                                lv["min_lsb"], lv["max_lsb"], lv["clipped"]))
    if m:
        lines.append("")
        lines.append("tone: %.3f Hz  fund %.2f dBFS  DC %.1f LSB  rms %.2f dBFS"
                     % (m["freq_hz"], m["fund_dbfs"], m["dc_lsb"], m["rms_dbfs"]))
        lines.append("THD %s dBc  THD+N %s dBc  SNR %s dB  SINAD %s dB  ENOB %s"
                     % (m["thd_dbc"], m["thdn_dbc"], m["snr_db"], m["sinad_db"], m["enob"]))
        lines.append("noise %.2f dBFS (%.2f dBFS/Hz)  harmonic floor %s dBc"
                     % (m["noise_dbfs"], m["noise_floor_dbfs_per_hz"] or 0.0,
                        m["harm_floor_dbc"]))
        lines.append("")
        lines.append("  H   freq, Hz      dBc      dBFS   alias  below floor")
        for row in m.get("harmonics", []):
            lines.append("  %-3s %-10s %-8s %-8s %-6s %s" % (
                row.get("h"), fmt_value(row.get("freq_hz")), fmt_value(row.get("dbc")),
                fmt_value(row.get("dbfs")), "yes" if row.get("aliased") else "no",
                "yes" if row.get("below_floor") else "no"))
        if m.get("spurs"):
            lines.append("  spurs: " + ", ".join("%.1f Hz %s dBc" % (s["freq_hz"], s["dbc"])
                                                 for s in m["spurs"]))
    ch = out.get("channels")
    if ch:
        lines.append("")
        lines.append("L/R: gain %.4f dB  phase %.2f deg  polarity %s  pair skew %.3f samples"
                     % (ch["gain_lr_db"], ch["phase_deg"], ch["polarity"],
                        ch["pair_skew_samples"]))
    tr = out.get("transparency")
    if tr:
        lines.append("")
        lines.append("transparency: %d mismatches, max %d LSB, compared %d frames"
                     % (tr["mismatch_count"], tr["mismatch_lsb_max"], tr["compared_frames"]))
    return "\n".join(lines)


def cmd_selftest(args):
    from .selftest import run_selftest
    result = run_selftest(verbose=args.verbose)
    _emit(result, _json_flag(args))
    if _json_flag(args) != "-":
        for check in result["checks"]:
            print("%-34s %s%s" % (check["name"], "PASS" if check["pass"] else "FAIL",
                                  "" if check["pass"] else ": " + check.get("detail", "")))
        print("RESULT: %s (%d checks)" % (result["result"], len(result["checks"])))
    return EXIT_OK if result["result"] == "PASS" else EXIT_CHECK


def cmd_suite(args):
    suite = load_suite(args.suite)
    name = suite.get("suite") or os.path.splitext(os.path.basename(args.suite))[0]
    tool_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = args.out or os.path.join(tool_root, "runs", "%s-%s" % (stamp(), name))
    if not args.dry_run:
        ensure_dir(out_dir)
    rows = run_suite(suite, out_dir, only=_parse_list(args.only, str) if args.only else None,
                     resume=args.resume, dry_run=args.dry_run, device=args.device,
                     baseline=args.baseline)
    meta = {
        "suite_path": os.path.abspath(args.suite),
        "suite_title": suite.get("title"),
        "build": suite.get("build"),
        "out_dir": os.path.abspath(out_dir),
        "dry_run": bool(args.dry_run),
    }
    payload = write_results(out_dir, name, rows, meta) if not args.no_write else {
        "suite": name, "items": rows, "summary": status_counts(rows), "meta": meta}
    _emit(payload, _json_flag(args))
    if _json_flag(args) != "-":
        print(format_table(rows, title="suite %s  build %s  out %s" % (
            name, (suite.get("build") or {}).get("note", "-"), out_dir)))
        print("\nTOTAL: %s" % status_counts(rows))
        if args.dry_run:
            est = sum((r.get("metrics") or {}).get("estimated_s", 0.0) for r in rows)
            print("estimated wall time: %.1f s (offline analysis is ~0.05 s/item)"
                  % est)
        if not args.no_write:
            print("reports: %s" % out_dir)
    statuses = [r.get("status") for r in rows]
    if FAIL in statuses:
        return EXIT_CHECK
    if ERROR in statuses:
        return EXIT_CAPTURE
    return EXIT_OK


def cmd_matrix(args):
    fs_list = _parse_list(args.fs, int)
    freqs = _parse_list(args.freqs, float)
    ref_freq = float(args.ref_freq)
    if ref_freq not in freqs:
        freqs = [ref_freq] + freqs
    items = []
    for fs in fs_list:
        ref_id = "ref_%d" % fs
        ref_item = {
            "id": ref_id, "type": "level", "title": "reference level",
            "cond": "%g Hz, fs %d" % (ref_freq, fs), "fs": fs,
            "freq": ref_freq,
            "limits": {"fund_dbfs": [-30, 0]},
        }
        if args.live:
            ref_item["live"] = True
            ref_item["stim"] = {"wave": "tone", "freq": ref_freq, "amp_db": args.amp_db,
                                "tone_ms": args.tone_ms, "guard_ms": args.guard_ms}
        else:
            ref_item["capture"] = args.pattern.format(fs=fs, freq=ref_freq)
        items.append(ref_item)
        for f in freqs:
            if f == ref_freq:
                continue
            item = {
                "id": "gain_%g_%d" % (f, fs), "type": "response",
                "title": "response at %g Hz" % f,
                "cond": "%g Hz, fs %d" % (f, fs), "fs": fs, "freq": f,
                "ref": ref_id, "limits": {"gain_db": [-3.0, 0.25]},
            }
            if not args.live:
                item["capture"] = args.pattern.format(fs=fs, freq=f)
            else:
                item["live"] = True
                item["stim"] = {"wave": "tone", "freq": f, "amp_db": args.amp_db,
                                "tone_ms": args.tone_ms, "guard_ms": args.guard_ms}
            items.append(item)
    suite = {
        "version": 1, "suite": args.name, "title": args.title or args.name,
        "defaults": {"map": args.map, "auto_window": True},
        "items": items,
    }
    if args.live:
        suite["defaults"].update({"la_rate": args.la_rate, "device": args.device})
    else:
        suite["captures_dir"] = args.captures_dir
    write_json(args.out, suite)
    print("wrote %s (%d items, %d fs x %d freqs)" % (args.out, len(items), len(fs_list), len(freqs)))
    return EXIT_OK


def cmd_seq(args):
    freqs = _parse_list(args.freqs, float)
    seq = build_sweep_seq(freqs, args.fs, args.bits, channels=args.channels,
                          amp_db=args.amp_db, tone_ms=args.tone_ms,
                          guard_ms=args.guard_ms)
    write_json(args.out, seq)
    print("wrote %s (%d points, %.3f s per loop)" % (
        args.out, len(freqs), _seq_seconds(seq)))
    return EXIT_OK


def _seq_seconds(seq):
    return sum(s.get("samples", 0) for s in seq["segments"]) / float(seq["sample_rate"])


def cmd_capture(args):
    spec = load_map(args.map)
    if args.bck:
        bck = args.bck
    else:
        fs = args.fs
        if not fs:
            raise Fail(EXIT_USAGE, "--fs or --bck is required to pick the LA rate")
        bck = fs * (spec.slot_bits or (spec.data_bits + spec.msb_offset)) * spec.channels
    rate = capmod.pick_rate(bck, preferred=args.la_rate)
    info = capmod.capture(args.out, rate, channels=args.la_channels,
                          samples=args.samples, duration_ms=args.ms,
                          threshold=args.threshold)
    capmod.write_sidecar(args.out, info, {"map": spec.name})
    _emit(info, _json_flag(args))
    if _json_flag(args) != "-":
        print(json.dumps(info, ensure_ascii=False, indent=2))
    return EXIT_OK


def cmd_compare(args):
    def load(path):
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    a, b = load(args.a), load(args.b)
    rows = compare_rows(a.get("items", []), b.get("items", []))
    payload = {"a": os.path.abspath(args.a), "b": os.path.abspath(args.b), "items": rows}
    _emit(payload, _json_flag(args))
    if _json_flag(args) != "-":
        print("%-22s %-12s %-12s %-10s %-8s %-8s" % ("ID", "OLD", "NEW", "DELTA",
                                                     "OLD_ST", "NEW_ST"))
        for r in rows:
            print("%-22s %-12s %-12s %-10s %-8s %-8s" % (
                r["id"], fmt_value(r["old_value"]), fmt_value(r["new_value"]),
                fmt_value(r["delta"]), r["old_status"], r["new_status"]))
    return EXIT_OK


def build_parser():
    p = argparse.ArgumentParser(
        prog="thd.py",
        description="Digital audio path measurements from SLogic/sigrok captures.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  thd.py analyze cap.sr --map revh7_monitor --freq 10000
  thd.py suite presets/revh7_monitor_offline.json --out runs/revh7
  thd.py matrix --fs 44100,48000,96000 --freqs 1000,10000,20000 \\
      --captures-dir caps --pattern "{freq}_{fs}.sr" --out suite.json
  thd.py capture --out cap.sr --map revh7_monitor --fs 44100 --ms 40
""")
    p.add_argument("--version", action="version", version="thdaudiometer " + __version__)
    sub = p.add_subparsers(dest="cmd", required=True)

    d = sub.add_parser("doctor", help="check LA, sigrok, siggen and python deps")
    d.add_argument("--scan", action="store_true", help="also scan for the device")
    d.add_argument("--json", default=None)
    d.set_defaults(func=cmd_doctor)

    st = sub.add_parser("selftest", help="run offline self-tests")
    st.add_argument("--json", default=None)
    st.add_argument("--verbose", action="store_true")
    st.set_defaults(func=cmd_selftest)

    a = sub.add_parser("analyze", help="analyze one capture")
    a.add_argument("capture")
    a.add_argument("--map", required=True)
    a.add_argument("--freq", type=float, default=None, help="expected tone frequency")
    a.add_argument("--harmonics", type=int, default=10)
    a.add_argument("--spurs", type=int, default=5)
    a.add_argument("--stim", default=None, help="source WAV/raw for transparency")
    a.add_argument("--stim-bits", type=int, default=None)
    a.add_argument("--stim-fs", type=int, default=None)
    a.add_argument("--stim-channels", type=int, default=None)
    a.add_argument("--window-start-ms", type=float, default=None)
    a.add_argument("--window-length-ms", type=float, default=None)
    a.add_argument("--no-auto-window", action="store_true")
    a.add_argument("--json", default=None)
    a.set_defaults(func=cmd_analyze)

    s = sub.add_parser("suite", help="run a suite of measurements and list results")
    s.add_argument("suite")
    s.add_argument("--out", default=None, help="run directory (default runs/<stamp>-<suite>)")
    s.add_argument("--only", default=None, help="comma-separated item IDs")
    s.add_argument("--resume", action="store_true")
    s.add_argument("--dry-run", action="store_true")
    s.add_argument("--device", default=None, help="audio device for live items")
    s.add_argument("--baseline", default=None, help="previous run directory or results.json")
    s.add_argument("--no-write", action="store_true")
    s.add_argument("--json", default=None)
    s.set_defaults(func=cmd_suite)

    m = sub.add_parser("matrix", help="generate a fs x frequency suite")
    m.add_argument("--fs", required=True)
    m.add_argument("--freqs", required=True)
    m.add_argument("--ref-freq", type=float, default=1000.0)
    m.add_argument("--name", default="matrix")
    m.add_argument("--title", default=None)
    m.add_argument("--map", required=True)
    m.add_argument("--captures-dir", default="captures")
    m.add_argument("--pattern", default="{freq}_{fs}.sr")
    m.add_argument("--live", action="store_true")
    m.add_argument("--device", default="REFLEX")
    m.add_argument("--la-rate", type=float, default=None)
    m.add_argument("--amp-db", type=float, default=-6.0)
    m.add_argument("--tone-ms", type=float, default=60.0)
    m.add_argument("--guard-ms", type=float, default=10.0)
    m.add_argument("--out", required=True)
    m.set_defaults(func=cmd_matrix)

    q = sub.add_parser("seq", help="write a marker+guard+tone sweep seq.json")
    q.add_argument("--freqs", required=True)
    q.add_argument("--fs", type=int, default=48000)
    q.add_argument("--bits", type=int, default=24)
    q.add_argument("--channels", type=int, default=2, choices=(1, 2))
    q.add_argument("--amp-db", type=float, default=-6.0)
    q.add_argument("--tone-ms", type=float, default=70.0)
    q.add_argument("--guard-ms", type=float, default=10.0)
    q.add_argument("--out", required=True)
    q.set_defaults(func=cmd_seq)

    c = sub.add_parser("capture", help="bounded capture with the SLogic16U3")
    c.add_argument("--out", required=True)
    c.add_argument("--map", required=True)
    c.add_argument("--fs", type=int, default=None)
    c.add_argument("--bck", type=float, default=None)
    c.add_argument("--la-rate", type=float, default=None)
    c.add_argument("--la-channels", type=int, default=16, choices=(4, 8, 16))
    c.add_argument("--samples", type=int, default=None)
    c.add_argument("--ms", type=float, default=40.0)
    c.add_argument("--threshold", default="1.7-1.7")
    c.add_argument("--json", default=None)
    c.set_defaults(func=cmd_capture)

    cmp = sub.add_parser("compare", help="compare two results.json files")
    cmp.add_argument("a")
    cmp.add_argument("b")
    cmp.add_argument("--json", default=None)
    cmp.set_defaults(func=cmd_compare)
    return p


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.func(args))
    except Fail as exc:
        print("error: %s" % exc, file=sys.stderr)
        return exc.code
    except (DecodeError, SrError, StimError, SuiteError) as exc:
        print("error: %s" % exc, file=sys.stderr)
        return EXIT_FORMAT
    except (ValueError, OSError) as exc:
        print("error: %s" % exc, file=sys.stderr)
        return EXIT_FORMAT
    except capmod.CaptureError as exc:
        print("error: %s" % exc, file=sys.stderr)
        return exc.code
    except KeyboardInterrupt:
        return 130
