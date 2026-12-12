"""Frequency-response aggregation: -3 dB point, dB/oct slope, ripple."""
import math


def _interp_logf(f1, g1, f2, g2, target):
    if f1 <= 0 or f2 <= 0 or f2 == f1:
        return None
    t = (math.log(f2) - math.log(f1))
    if t == 0:
        return None
    # linear in gain, linear in log2(f) (standard audio interpolation)
    x1, x2 = math.log2(f1), math.log2(f2)
    if g2 == g1:
        return 2.0 ** x1
    frac = (target - g1) / (g2 - g1)
    return 2.0 ** (x1 + frac * (x2 - x1))


def summarize(points, band_max_hz=None, passband=(20.0, 20000.0),
              slope_band=None, target_db=-3.0):
    """points: iterable of {freq_hz, gain_db} (gain relative to the reference).

    Returns a dict with f_minus3db_hz (or None + reason), slope_db_per_oct,
    ripple_db, edge_droop_db, n_points, band_max_hz.
    """
    pts = sorted((float(p["freq_hz"]), float(p["gain_db"]))
                 for p in points if p.get("gain_db") is not None and p.get("freq_hz"))
    out = {
        "n_points": len(pts),
        "band_max_hz": band_max_hz,
        "f_minus3db_hz": None,
        "f_minus3db_reason": None,
        "slope_db_per_oct": None,
        "slope_r2": None,
        "slope_band_hz": None,
        "ripple_db": None,
        "passband_hz": list(passband),
        "edge_droop_db": None,
    }
    if not pts:
        out["f_minus3db_reason"] = "no valid points"
        return out

    out["edge_droop_db"] = round(pts[-1][1], 4)
    out["freq_range_hz"] = [round(pts[0][0], 3), round(pts[-1][0], 3)]
    rises = []
    for (f1, g1), (f2, g2) in zip(pts, pts[1:]):
        if g2 > g1 + 0.1:
            rises.append({"from_hz": f1, "to_hz": f2,
                          "from_db": round(g1, 3), "to_db": round(g2, 3)})
    out["non_monotonic"] = bool(rises)
    out["non_monotonic_points"] = rises

    # -3 dB crossing, interpolated in log2(f)
    crossing = None
    if pts[0][1] <= target_db:
        crossing = pts[0][0]
        out["f_minus3db_reason"] = "already below %.1f dB at the lowest point" % target_db
    else:
        for (f1, g1), (f2, g2) in zip(pts, pts[1:]):
            if g1 > target_db >= g2:
                crossing = _interp_logf(f1, g1, f2, g2, target_db)
                break
    if crossing is not None:
        out["f_minus3db_hz"] = round(crossing, 3)
        out.pop("f_minus3db_reason", None)
    elif pts[-1][1] > target_db:
        top = band_max_hz if band_max_hz else pts[-1][0]
        out["f_minus3db_reason"] = ("not reached: gain is %.3f dB at %.0f Hz; "
                                    "band ends at %.0f Hz" % (pts[-1][1], pts[-1][0], top))

    # passband ripple over the requested band (clipped to measured points)
    lo, hi = passband
    band = [g for f, g in pts if lo <= f <= hi]
    if len(band) >= 2:
        out["ripple_db"] = round(max(band) - min(band), 4)
        out["passband_points"] = len(band)

    # slope in dB/oct, least squares on log2(f)
    if slope_band:
        s1, s2 = slope_band
    else:
        s1, s2 = (pts[0][0], pts[-1][0])
    sel = [(f, g) for f, g in pts if s1 <= f <= s2]
    if len(sel) >= 2 and sel[-1][0] > sel[0][0]:
        xs = [math.log2(f) for f, _ in sel]
        ys = [g for _, g in sel]
        mx = sum(xs) / len(xs)
        my = sum(ys) / len(ys)
        sxx = sum((x - mx) ** 2 for x in xs)
        sxy = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
        slope = sxy / sxx if sxx else None
        if slope is not None:
            ss_res = sum((y - (my + slope * (x - mx))) ** 2 for x, y in zip(xs, ys))
            ss_tot = sum((y - my) ** 2 for y in ys)
            out["slope_db_per_oct"] = round(slope, 4)
            out["slope_r2"] = round(1.0 - ss_res / ss_tot, 5) if ss_tot > 0 else None
            out["slope_band_hz"] = [round(s1, 3), round(s2, 3)]
            out["slope_points"] = len(sel)
    return out
