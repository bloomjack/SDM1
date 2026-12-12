"""Limits, verdicts and stable status names."""
import math

PASS = "PASS"
FAIL = "FAIL"
WARN = "WARN"
SKIP = "SKIP"
INVALID = "INVALID"
ERROR = "ERROR"

SEVERITY = {PASS: 0, WARN: 1, SKIP: 2, INVALID: 3, FAIL: 4, ERROR: 5}


def worst(statuses):
    out = PASS
    for s in statuses:
        if SEVERITY.get(s, 0) > SEVERITY.get(out, 0):
            out = s
    return out


def parse_limit(spec):
    """[lo, hi] | {"min":..,"max":..} | number (exact) -> (lo, hi)."""
    if isinstance(spec, (int, float)):
        return float(spec), float(spec)
    if isinstance(spec, (list, tuple)):
        if len(spec) != 2:
            raise ValueError("limit list must be [min, max]")
        return (None if spec[0] is None else float(spec[0]),
                None if spec[1] is None else float(spec[1]))
    if isinstance(spec, dict):
        lo = spec.get("min", spec.get("lo"))
        hi = spec.get("max", spec.get("hi"))
        return (None if lo is None else float(lo), None if hi is None else float(hi))
    raise ValueError("unsupported limit %r" % (spec,))


def evaluate(value, spec, warn_frac=0.0):
    """Return (status, margin, limit_lo, limit_hi).

    WARN is opt-in (`warn_frac` > 0) because a 20% margin of a wide dB limit
    (for example THD -200..-90) is not "close" in any useful sense.
    """
    if value is None or (isinstance(value, float) and math.isnan(value)):
        return SKIP, None, None, None
    lo, hi = parse_limit(spec)
    if lo is not None and value < lo:
        return FAIL, value - lo, lo, hi
    if hi is not None and value > hi:
        return FAIL, value - hi, lo, hi
    margin = None
    if lo is not None and hi is not None:
        margin = min(value - lo, hi - value)
        if hi > lo and margin < warn_frac * (hi - lo):
            return WARN, margin, lo, hi
    elif lo is not None:
        margin = value - lo
    elif hi is not None:
        margin = hi - value
    return PASS, margin, lo, hi


def limit_text(spec):
    try:
        lo, hi = parse_limit(spec)
    except ValueError:
        return str(spec)
    if lo is not None and hi is not None:
        return "%g..%g" % (lo, hi)
    if lo is not None:
        return ">= %g" % lo
    if hi is not None:
        return "<= %g" % hi
    return "any"


def metric_value(metrics, key):
    """Resolve a limit key against a metrics dict, including h2_dbc-style rows."""
    if metrics is None:
        return None
    if key in metrics:
        return metrics[key]
    if key.startswith("h") and "_" in key:
        head, suffix = key.split("_", 1)
        if head[1:].isdigit():
            h = int(head[1:])
            for row in metrics.get("harmonics", []):
                if row.get("h") == h:
                    if row.get("aliased"):
                        return None
                    return row.get(suffix)
    if key == "dnr_db":
        fund = metrics.get("fund_dbfs")
        noise = metrics.get("noise_dbfs")
        if fund is not None and noise is not None:
            return fund - noise
    return None
