"""SLogic16U3 capture adapter (sigrok-cli) and environment doctor."""
import hashlib
import json
import os
import subprocess
import sys
import time

from .srzip import load_srzip, parse_rate

DEFAULT_LAUNCHER = r"C:\Users\HOME\Downloads\sigrok-cli-SLogic-2.3.2-windows-x86_64.exe"
DRIVER = "sipeed-slogic-analyzer"
RATES_MHZ = [5, 8, 10, 16, 20, 25, 32, 40, 50, 80, 100, 160, 200]
EXIT_DEVICE = 3
EXIT_CAPTURE = 4


class CaptureError(Exception):
    def __init__(self, message, code=EXIT_CAPTURE):
        super().__init__(message)
        self.code = code


def launcher_path():
    return os.environ.get("SLOGIC_CLI") or DEFAULT_LAUNCHER


def siggen_path():
    here = os.path.dirname(os.path.abspath(__file__))
    tool_root = os.path.dirname(here)
    tools_dir = os.path.dirname(tool_root)
    cand = os.path.join(tools_dir, "siggen", "siggen.py")
    if os.path.isfile(cand):
        return cand
    return None


def python_exe():
    return sys.executable


def run(cmd, timeout=120):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except FileNotFoundError as exc:
        raise CaptureError("command not found: %s" % exc, EXIT_DEVICE)
    except subprocess.TimeoutExpired:
        raise CaptureError("command timed out after %ss: %s" % (timeout, cmd), EXIT_CAPTURE)


def doctor(scan=False):
    launcher = launcher_path()
    out = {
        "launcher": launcher,
        "launcher_exists": os.path.isfile(launcher),
        "siggen": siggen_path(),
        "siggen_exists": bool(siggen_path()),
        "python": python_exe(),
        "numpy": None,
        "sigrok_version": None,
        "device": None,
        "ready": False,
        "problems": [],
    }
    try:
        import numpy
        out["numpy"] = numpy.__version__
    except Exception as exc:
        out["problems"].append("numpy: %s" % exc)
    if not out["launcher_exists"]:
        out["problems"].append("sigrok-cli launcher not found (set SLOGIC_CLI)")
    else:
        res = run([launcher, "--version"], timeout=60)
        text = (res.stdout or "") + (res.stderr or "")
        out["sigrok_version"] = text.strip().splitlines()[0] if text.strip() else None
        if res.returncode != 0 and "sigrok-cli" not in text.lower():
            out["problems"].append("launcher does not answer --version")
        if scan:
            res = run([launcher, "--driver", DRIVER, "--scan"], timeout=60)
            text = ((res.stdout or "") + (res.stderr or "")).strip()
            out["device"] = text or None
            if "sipeed" not in text.lower():
                out["problems"].append("no SLogic device found: %s" % (text or "no output"))
    if not out["siggen_exists"]:
        out["problems"].append("siggen.py not found next to thdaudiometer")
    out["ready"] = not out["problems"]
    return out


def pick_rate(bck_hz, preferred=None):
    need = max(8.0 * bck_hz, 1.0)
    if isinstance(preferred, str):
        preferred = parse_rate(preferred)
    if preferred:
        if preferred < need:
            raise CaptureError("requested LA rate %.1f MHz is below the %.1f MHz "
                               "needed for BCK %.3f MHz" % (preferred / 1e6, need / 1e6,
                                                           bck_hz / 1e6), EXIT_CAPTURE)
        return float(preferred)
    for mhz in RATES_MHZ:
        if mhz * 1e6 >= need:
            return mhz * 1e6
    raise CaptureError("no LA rate supports BCK %.3f MHz" % (bck_hz / 1e6), EXIT_CAPTURE)


def sample_budget(channels):
    # 16-channel mode was observed to cap at 2^21 samples; 4-channel mode allowed 4M.
    if channels <= 4:
        return 4_000_000
    return 2_097_152


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def capture(path, rate_hz, channels=16, samples=None, duration_ms=40.0,
            threshold="1.7-1.7", pattern="Normal", timeout=180):
    launcher = launcher_path()
    if not os.path.isfile(launcher):
        raise CaptureError("sigrok-cli launcher not found: %s" % launcher, EXIT_DEVICE)
    rate_mhz = rate_hz / 1e6
    if rate_mhz not in [float(x) for x in RATES_MHZ]:
        # sigrok clamps; be explicit instead of silently changing the time base
        raise CaptureError("LA rate %g MHz is not an advertised SLogic rate" % rate_mhz,
                           EXIT_CAPTURE)
    if samples is None:
        samples = int(round(rate_hz * duration_ms / 1000.0))
    budget = sample_budget(channels)
    if samples > budget:
        raise CaptureError("requested %d samples exceeds the %d-sample budget for "
                           "%d channels" % (samples, budget, channels), EXIT_CAPTURE)
    if channels not in (4, 8, 16):
        raise CaptureError("logic_channels must be 4, 8 or 16", EXIT_CAPTURE)
    config = ("logic_channels=%d:samplerate=%dm:voltage_threshold=%s:pattern=%s"
              % (channels, int(round(rate_mhz)), threshold, pattern))
    cmd = [launcher, "--driver", DRIVER, "--config", config,
           "--samples", str(samples), "-o", path, "-O", "srzip"]
    out_dir = os.path.dirname(os.path.abspath(path))
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    if os.path.exists(path):
        os.remove(path)
    res = run(cmd, timeout=timeout)
    text = ((res.stdout or "") + (res.stderr or "")).strip()
    if res.returncode != 0 or not os.path.exists(path):
        raise CaptureError("capture failed (exit %s): %s" % (res.returncode, text),
                           EXIT_DEVICE if "No devices" in text or "in use" in text else EXIT_CAPTURE)
    # verify from the file, never from the exit code alone
    cap = load_srzip(path)
    if cap.rate != rate_hz:
        raise CaptureError("captured rate %.3f MHz does not match requested %.3f MHz"
                           % (cap.rate / 1e6, rate_hz / 1e6), EXIT_CAPTURE)
    info = {
        "path": path,
        "rate": cap.rate,
        "sample_count": cap.samples,
        "duration_s": cap.duration_s,
        "channels_requested": channels,
        "probes": cap.probes,
        "unitsize": cap.unitsize,
        "threshold": threshold,
        "command": " ".join(cmd),
        "log": text,
        "requested_samples": samples,
        "sha256": _sha256(path),
        "verified": cap.samples == samples,
    }
    if cap.samples != samples:
        info["note"] = "device returned %d of %d requested samples" % (cap.samples, samples)
    return info


def sidecar_path(sr_path):
    return os.path.splitext(sr_path)[0] + ".capture.json"


def write_sidecar(sr_path, info, extra=None):
    payload = dict(info)
    if extra:
        payload.update(extra)
    with open(sidecar_path(sr_path), "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False, indent=2)
        fh.write("\n")


def read_sidecar(sr_path):
    path = sidecar_path(sr_path)
    if not os.path.isfile(path):
        return None
    with open(path, "r", encoding="utf-8") as fh:
        return json.load(fh)
