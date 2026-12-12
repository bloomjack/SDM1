"""Audio-band metrics computed from decoded integer samples.

Everything here is deterministic and works on a single capture: level, tone
frequency, H2..HN, THD/THD+N/SNR/SINAD, noise floor, spurs, L/R phase and
crosstalk. Metrics that need a different stimulus (sweep, level series) are
handled by the suite layer, not here.
"""
import math
from dataclasses import dataclass, field

import numpy as np


@dataclass
class ToneMetrics:
    frames: int
    fs: float
    data_bits: int
    freq_hz: float
    freq_hint_hz: float = None
    freq_error_hz: float = None
    dc_lsb: float = 0.0
    dc_dbfs: float = 0.0
    rms_dbfs: float = 0.0
    peak_dbfs: float = 0.0
    crest_db: float = 0.0
    clipped: int = 0
    fund_dbfs: float = 0.0
    fund_lsb: float = 0.0
    residual_dbfs: float = 0.0
    noise_dbfs: float = 0.0
    noise_floor_dbfs_per_hz: float = None
    thd_dbc: float = None
    thd_percent: float = None
    thdn_dbc: float = None
    snr_db: float = None
    sinad_db: float = None
    enob: float = None
    harm_floor_dbc: float = None
    harmonics_used: int = 0
    harmonics: list = field(default_factory=list)
    spurs: list = field(default_factory=list)
    notes: list = field(default_factory=list)

    def as_dict(self):
        d = dict(self.__dict__)
        return d


def _amp_at(x, t, f):
    """Least squares sine amplitude at f with a DC term; returns (amp, resid_rms, coef)."""
    w = 2.0 * math.pi * f
    A = np.empty((x.size, 3), dtype=np.float64)
    A[:, 0] = np.sin(w * t)
    A[:, 1] = np.cos(w * t)
    A[:, 2] = 1.0
    coef, *_ = np.linalg.lstsq(A, x, rcond=None)
    resid = x - A @ coef
    return float(math.hypot(coef[0], coef[1])), float(np.sqrt(np.mean(resid ** 2))), coef


def refine_frequency(x, fs, hint=None, span_bins=3.0):
    """Maximum-likelihood tone frequency from a Gaussian-windowed periodogram.

    A 40 ms capture has ~24 Hz Rayleigh resolution. A plain FFT bin peak or a
    least-squares amplitude grid is biased (fitting at the amplitude maximum
    absorbs leakage); the periodogram peak of a Gaussian-windowed record is the
    ML estimate and, on the bench captures, drops the residual from -50 dBFS to
    -90 dBFS. The golden-section search evaluates the DTFT at arbitrary f.
    """
    n = x.size
    if n < 32:
        raise ValueError("need at least 32 samples")
    x = x.astype(np.float64)
    t = np.arange(n) / float(fs)
    bin_hz = fs / n
    if hint:
        f0 = float(hint)
    else:
        win = np.blackman(n)
        spec = np.abs(np.fft.rfft((x - x.mean()) * win))
        k = int(np.argmax(spec[1:]) + 1) if spec.size > 1 else 0
        f0 = k * bin_hz
    if f0 <= 0:
        raise ValueError("cannot estimate tone frequency")

    sigma = n / 6.0
    w = np.exp(-0.5 * ((np.arange(n) - (n - 1) / 2.0) / sigma) ** 2)
    xw = (x - x.mean()) * w

    def power(f):
        z = np.sum(xw * np.exp(-2j * math.pi * f * t))
        return float(abs(z) ** 2)

    lo = max(1.0, f0 - span_bins * bin_hz)
    hi = min(fs / 2.0 * 0.999, f0 + span_bins * bin_hz)
    gr = (math.sqrt(5.0) - 1.0) / 2.0
    a, b = lo, hi
    c = b - gr * (b - a)
    d = a + gr * (b - a)
    pc, pd = power(c), power(d)
    for _ in range(70):
        if pc > pd:
            b, d, pd = d, c, pc
            c = b - gr * (b - a)
            pc = power(c)
        else:
            a, c, pc = c, d, pd
            d = a + gr * (b - a)
            pd = power(d)
    f_final = (a + b) / 2.0
    amp, resid, _ = _amp_at(x, t, f_final)
    return f_final, amp, resid


def _db(value, ref):
    if value is None or ref is None or value <= 0 or ref <= 0:
        return None
    return 20.0 * math.log10(value / ref)


def _fit_harmonics(x, fs, f0, harmonics):
    """Simultaneous LS fit of DC + H1..HN. Returns coef, amplitudes and mask."""
    n = x.size
    t = np.arange(n) / float(fs)
    used = [h for h in range(1, harmonics + 1) if h * f0 < fs / 2.0 * 0.999]
    cols = []
    for h in used:
        w = 2.0 * math.pi * h * f0
        cols.append(np.sin(w * t))
        cols.append(np.cos(w * t))
    cols.append(np.ones(n))
    A = np.column_stack(cols)
    coef, *_ = np.linalg.lstsq(A, x, rcond=None)
    amps = {}
    phases = {}
    for idx, h in enumerate(used):
        a, b = coef[2 * idx], coef[2 * idx + 1]
        amps[h] = float(math.hypot(a, b))
        phases[h] = float(math.degrees(math.atan2(b, a)))
    return coef, A, used, amps, phases


def _spurs(x, fs, fund_dbfs, amp_ref, max_spurs=5, ignore_hz=()):
    if max_spurs <= 0:
        return []
    n = x.size
    win = np.blackman(n)
    spec = np.abs(np.fft.rfft(x * win))
    freqs = np.fft.rfftfreq(n, 1.0 / fs)
    coherent = np.sum(win)
    amp = 2.0 * spec / coherent
    floor = np.median(amp[1:]) if amp.size > 2 else 0.0
    idx = np.argsort(amp[1:])[::-1] + 1
    out = []
    for k in idx:
        f = float(freqs[k])
        if f < 20.0:
            continue
        if any(abs(f - g) < 2.5 * fs / n for g in ignore_hz):
            continue
        if amp[k] <= floor * 6.0:
            break
        out.append({
            "freq_hz": round(f, 3),
            "dbc": round(_db(amp[k], amp_ref), 2) if amp_ref else None,
            "dbfs": round(_db(amp[k], (1 << 23)), 2) if False else None,
        })
        if len(out) >= max_spurs:
            break
    return out


def basic_level(samples, data_bits):
    """DC/RMS/peak without assuming a tone (DC, ramp, silence captures)."""
    x = np.asarray(samples, dtype=np.float64)
    if x.size == 0:
        return None
    full = float(1 << (data_bits - 1))
    dc = float(x.mean())
    rms_raw = float(np.sqrt(np.mean(x ** 2)))
    rms_ac = float(np.sqrt(np.mean((x - dc) ** 2)))
    peak = float(np.max(np.abs(x)))
    return {
        "frames": int(x.size),
        "dc_lsb": round(dc, 3),
        "dc_dbfs": round(_db(abs(dc), full), 3) if dc else None,
        "rms_dbfs": round(_db(rms_raw, full), 3) if rms_raw else None,
        "rms_ac_dbfs": round(_db(rms_ac, full), 3) if rms_ac else None,
        "peak_dbfs": round(_db(peak, full), 3) if peak else None,
        "crest_db": round(_db(peak, rms_ac), 3) if peak and rms_ac else None,
        "min_lsb": int(x.min()),
        "max_lsb": int(x.max()),
        "clipped": int(np.count_nonzero(np.abs(x) >= full)),
    }


def analyze_tone(samples, fs, data_bits, f_hint=None, harmonics=10, max_spurs=5):
    x = np.asarray(samples, dtype=np.int64)
    n = int(x.size)
    if n < 64:
        raise ValueError("need at least 64 frames, got %d" % n)
    full = float(1 << (data_bits - 1))
    xf = x.astype(np.float64)
    dc = float(xf.mean())
    rms = float(np.sqrt(np.mean((xf - dc) ** 2)))
    peak = float(np.max(np.abs(xf)))
    clipped = int(np.count_nonzero(np.abs(x) >= int(full)))

    f_est, amp_ls, resid = refine_frequency(xf, fs, hint=f_hint)
    f0 = float(f_est)

    coef, A, used, amps, phases = _fit_harmonics(xf, fs, f0, harmonics)
    fund = amps.get(1, 0.0)
    fund_rms = fund / math.sqrt(2.0)
    resid_all = xf - A @ coef
    noise_rms = float(np.sqrt(np.mean(resid_all ** 2)))

    fund_mask = np.zeros(A.shape[1], dtype=bool)
    fund_mask[0:2] = True
    fund_mask[-1] = True
    resid_fund = xf - A[:, fund_mask] @ coef[fund_mask]
    thdn_rms = float(np.sqrt(np.mean(resid_fund ** 2)))

    dist_power = 0.0
    for h in used:
        if h == 1:
            continue
        dist_power += amps[h] ** 2
    thd_amp = math.sqrt(dist_power) if dist_power > 0 else 0.0
    thd_dbc = _db(thd_amp, fund) if fund > 0 else None
    thdn_dbc = _db(thdn_rms, fund_rms) if fund_rms > 0 else None
    snr_db = _db(fund_rms, noise_rms) if fund_rms > 0 else None
    sinad_db = _db(fund_rms, thdn_rms) if fund_rms > 0 else None

    sigma_amp = noise_rms * math.sqrt(2.0 / n) if n else None
    harm_floor = _db(3.0 * sigma_amp, fund) if sigma_amp and fund > 0 else None

    harmonic_rows = []
    for h in range(2, harmonics + 1):
        aliased = h * f0 >= fs / 2.0 * 0.999
        if aliased:
            harmonic_rows.append({
                "h": h, "freq_hz": round(h * f0, 3), "dbc": None, "dbfs": None,
                "aliased": True, "below_floor": None,
            })
            continue
        a = amps.get(h)
        if a is None:
            continue
        dbc = _db(a, fund)
        below = harm_floor is not None and dbc is not None and dbc < harm_floor
        harmonic_rows.append({
            "h": h, "freq_hz": round(h * f0, 3),
            "dbc": round(dbc, 2) if dbc is not None else None,
            "dbfs": round(_db(a, full), 2),
            "aliased": False, "below_floor": bool(below),
        })

    ignore = [h * f0 for h in used] + [0.0]
    spur_rows = _spurs(resid_all, fs, None, fund, max_spurs=max_spurs, ignore_hz=ignore)
    for row in spur_rows:
        row["dbfs"] = round(_db(10 ** (row["dbc"] / 20.0) * fund, full), 2) if row["dbc"] is not None else None

    m = ToneMetrics(
        frames=n, fs=float(fs), data_bits=int(data_bits),
        freq_hz=round(f_est, 4),
        freq_hint_hz=f_hint,
        freq_error_hz=round(f_est - f_hint, 4) if f_hint else None,
        dc_lsb=round(dc, 3), dc_dbfs=round(_db(abs(dc), full), 3) if dc else None,
        rms_dbfs=round(_db(rms, full), 3),
        peak_dbfs=round(_db(peak, full), 3),
        crest_db=round(_db(peak, rms), 3) if rms else None,
        clipped=clipped,
        fund_dbfs=round(_db(fund, full), 3),
        fund_lsb=round(fund, 3),
        residual_dbfs=round(_db(noise_rms, full), 3) if noise_rms else None,
        noise_dbfs=round(_db(noise_rms, full), 3) if noise_rms else None,
        noise_floor_dbfs_per_hz=(round(_db(noise_rms, full) - 10.0 * math.log10(fs / 2.0), 3)
                                 if noise_rms else None),
        thd_dbc=round(thd_dbc, 2) if thd_dbc is not None else None,
        thd_percent=round(100.0 * thd_amp / fund, 6) if fund > 0 else None,
        thdn_dbc=round(thdn_dbc, 2) if thdn_dbc is not None else None,
        snr_db=round(snr_db, 2) if snr_db is not None else None,
        sinad_db=round(sinad_db, 2) if sinad_db is not None else None,
        enob=round((sinad_db - 1.76) / 6.02, 2) if sinad_db is not None else None,
        harm_floor_dbc=round(harm_floor, 2) if harm_floor is not None else None,
        harmonics_used=len([h for h in used if h > 1]),
        harmonics=harmonic_rows,
        spurs=spur_rows,
    )
    if any(row["aliased"] for row in harmonic_rows):
        m.notes.append("harmonics above Nyquist are excluded from THD")
    return m


def channel_pair(left, right, fs, data_bits, f_hint, harmonics=10):
    """L/R gain match, crosstalk and phase/skew at the tone frequency."""
    ml = analyze_tone(left, fs, data_bits, f_hint=f_hint, harmonics=harmonics, max_spurs=0)
    mr = analyze_tone(right, fs, data_bits, f_hint=f_hint, harmonics=harmonics, max_spurs=0)
    fl = ml.freq_hz
    fr = mr.freq_hz
    f = fl if fl else (f_hint or ((fl + fr) / 2.0))
    xl = np.asarray(left, dtype=np.float64)
    xr = np.asarray(right, dtype=np.float64)
    _, _, cl = _amp_at(xl, np.arange(xl.size) / fs, f)
    _, _, cr = _amp_at(xr, np.arange(xr.size) / fs, f)
    al = math.hypot(cl[0], cl[1])
    ar = math.hypot(cr[0], cr[1])
    phl = math.degrees(math.atan2(cl[1], cl[0]))
    phr = math.degrees(math.atan2(cr[1], cr[0]))
    dphi = (phr - phl + 180.0) % 360.0 - 180.0
    polarity = "inverted" if abs(dphi) > 90.0 else "same"
    if dphi > 90.0:
        dphi_norm = dphi - 180.0
    elif dphi < -90.0:
        dphi_norm = dphi + 180.0
    else:
        dphi_norm = dphi
    skew_samples = -dphi_norm / 360.0 * fs / f if f else None
    return {
        "left": ml.as_dict(),
        "right": mr.as_dict(),
        "freq_hz": round(f, 4),
        "gain_lr_db": round(_db(ar, al), 4) if al > 0 else None,
        "phase_deg": round(dphi, 3),
        "polarity": polarity,
        "pair_skew_samples": round(skew_samples, 4) if skew_samples is not None else None,
        "xtalk_lr_db": round(_db(ar, al), 2) if al > 0 else None,
        "xtalk_rl_db": round(_db(al, ar), 2) if ar > 0 else None,
    }
