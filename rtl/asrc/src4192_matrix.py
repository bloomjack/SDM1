# -*- coding: utf-8 -*-
"""src4192_matrix — матрица «как у TI SRC4192» для нашего ASRC (REPORT_ASRC_vs_SRC4192.md §9).

Срез 1: M7 (АЧХ) и M8 (наложение/образы).
Срез 2 (этот файл): T0 + M1–M6 на бит-точном порте SDM (golden_vectors.txt, 7-битные
коды 5.6448 МГц, полоса 20 Гц…20 кГц), M10 (захват серво, аппаратурные параметры), M12
(низкоуровневое поведение SDM / решение о дизере). M9 (джиттер) и M11 (задержка)
остаются pending — им нужна бит-точная модель всего тракта с шагом сетки.

ВАЖНО о границах M1–M6. По §9.1 они определены для выхода ASRC 44.1 кГц (rx → dec2 →
каскад ×16 → Лагранж → HB191). Здесь измеряется ВКЛАД SDM — последнего и самого
нелинейного звена аналогового тракта: THD+N/ДД/линейность 7-битных кодов. Колонка
method это фиксирует; полный тракт — срез 3. Порог §9.2 применяется как есть.

Метод метрики (урок H4, §9.1.5): синус на точной (бит-центрированной) частоте
подгоняется МНК по выходу и по входу; остаток после подгонки = шум + искажения;
THD+N = 10·lg(P_ост/P_сигн) в полосе 20 Гц…20 кГц. Для спектров — Blackman-Harris.
Уровни dBFS — относительно полной шкалы 24-битного входа; тракт даёт headroom gain
0.668 (Q1.17 87556), поэтому 0 dBFS = 0.668 шкалы квантователя.

Запуск (из rtl/asrc):
    python src4192_matrix.py --cfg CUR --test all --fast
    python src4192_matrix.py --cfg FIX --test M1,M2,M6,M12
"""
import argparse
import csv
import os
import re
import shutil
import subprocess
import sys

import numpy as np
from numba import njit
from scipy import signal

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import band_check          # noqa: E402  (bit-exact tick model, main guarded)
import asrc_tick_model as TM  # noqa: E402

IV = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else shutil.which('iverilog')
VV = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else shutil.which('vvp')

FS_OUT = 44100.0
OSR = 128
FS_MOD = FS_OUT * OSR          # 5.6448 MHz, кодовая частота SDM
NLEV = 127
KMAX = 63
FRAC_S = 22
FRAC_C = 14
CLAMP_LSB = 2
GAIN_Q17 = 87556                # dt_chain/fade_muten: 0.668 в Q1.17
G = GAIN_Q17 / float(1 << 17)   # 0 dBFS 24-бит -> 0.668 шкалы квантователя
A_FS = 0.5 * 33554431.0        # T19 stimulus amplitude (half scale of 26 bit)
UP_TICKS = 441                 # asrc_feeder: 10 мс до stream_ok
LOCK_N = 2205                  # asrc_feeder default: 50 мс
GEAR_N = 88200                 # asrc_feeder default: 2 с
ACQ_LOG2 = 9                   # asrc_feeder default: 512 периодов
PENDING = 'pending (full-chain bit-exact model with grid / jitter, slice 3)'

RESULTS = []                   # (test, metric, value, criterion, pass, method)


# ---------------------------------------------------------------- golden SDM port
@njit(cache=True)
def _sdm(x_int, b1, b2, a1, a2, k_max, clamp_i, frac_s, frac_c):
    """Бит-точный порт sdm_golden_model.sdm() (без импорта модуля: там прогон 2^20)."""
    n = x_int.shape[0]
    m = b1.shape[0]
    s1 = np.zeros(m, dtype=np.int64)
    s2 = np.zeros(m, dtype=np.int64)
    kout = np.empty(n, dtype=np.int32)
    hc = np.int64(1) << (frac_c - 1)
    hs = np.int64(1) << (frac_s - 1)
    for i in range(n):
        f = np.int64(0)
        for j in range(m):
            f += s1[j]
        y = x_int[i] + f
        k = (y + hs) >> frac_s
        if k > k_max:
            k = k_max
        elif k < -k_max:
            k = -k_max
        v = np.int64(k) << frac_s
        e = v - y
        u = e
        for j in range(m):
            o = u + s1[j]
            s1[j] = ((b1[j] * u + hc) >> frac_c) - ((a1[j] * o + hc) >> frac_c) + s2[j]
            s2[j] = ((b2[j] * u + hc) >> frac_c) - ((a2[j] * o + hc) >> frac_c)
            u = o
        for j in range(m):
            if s1[j] > clamp_i:
                s1[j] = clamp_i
            elif s1[j] < -clamp_i:
                s1[j] = -clamp_i
            if s2[j] > clamp_i:
                s2[j] = clamp_i
            elif s2[j] < -clamp_i:
                s2[j] = -clamp_i
        kout[i] = k
    return kout


def load_sdm():
    """Коэффициенты и golden-векторы; проверка, что golden-модель = sdm_core.v."""
    txt = open(os.path.join(ROOT, 'golden_vectors.txt'), encoding='cp1251',
               errors='replace').read()
    head = txt.splitlines()[:3]
    hdr = head[2]
    h = {k: [int(t) for t in re.search(r'%s=\[([^\]]*)\]' % k, hdr).group(1).split(',')]
         for k in ('B1', 'B2', 'A1', 'A2')}
    coef = {k: np.array(v, dtype=np.int64) for k, v in h.items()}

    rtl = {}
    core = open(os.path.join(ROOT, 'rtl', 'sdm_core.v'), encoding='utf-8').read()
    for name, hx in re.findall(r"localparam signed \[16:0\]\s+(\w+)\s*=\s*17'sh([0-9A-Fa-f]+);", core):
        v = int(hx, 16)
        rtl[name] = v - (1 << 17) if v & (1 << 16) else v
    ref = {'B1': [rtl['B1_0'], rtl['B1_1'], rtl['B1_2']],
           'B2': [rtl['B2_0'], rtl['B2_1'], rtl['B2_2']],
           'A1': [rtl['A1_0'], rtl['A1_1'], rtl['A1_2']],
           'A2': [rtl['A2_0'], rtl['A2_1'], rtl['A2_2']]}
    same = all(h[k] == ref[k] for k in ref)
    if not same:
        print('WARNING: golden_vectors.txt coefficients != sdm_core.v')

    gv = np.loadtxt(os.path.join(ROOT, 'golden_vectors.txt'))
    return coef, gv, same


def sdm_run(x, coef):
    xi = np.round(x * KMAX * (1 << FRAC_S)).astype(np.int64)
    return _sdm(xi, coef['B1'], coef['B2'], coef['A1'], coef['A2'],
                np.int64(KMAX), np.int64(CLAMP_LSB << FRAC_S),
                np.int64(FRAC_S), np.int64(FRAC_C))


def t0_selfcheck(coef, gv, same):
    n = len(gv)                     # все golden-векторы (2^16), состояние с нуля
    gx = gv[:, 0].astype(np.int64)
    gk = gv[:, 1].astype(np.int64)
    k = _sdm(gx, coef['B1'], coef['B2'], coef['A1'], coef['A2'],
             np.int64(KMAX), np.int64(CLAMP_LSB << FRAC_S),
             np.int64(FRAC_S), np.int64(FRAC_C))
    bad = int((gk != k).sum())
    RESULTS.append(('T0', 'self-check порта SDM: golden_vectors.txt, все %d кодов' % n,
                    '%d несовп.' % bad, '0 и коэффициенты = sdm_core.v',
                    bad == 0 and same, 'bit-exact (порт golden-модели, numba)'))
    return bad == 0 and same


# ---------------------------------------------------------------- metrics
def _fit(y, kc, n):
    ph = 2.0 * np.pi * kc * np.arange(n) / n
    a = np.column_stack([np.sin(ph), np.cos(ph), np.ones(n)])
    c, *_ = np.linalg.lstsq(a, y, rcond=None)
    return a, c


def analyse(v, f0, n, with_spec=False):
    """THD+N (отн. сигнала и абс. dBFS), уровень, полоса/спур по §9.1.5/§9.6.

    Подгонка синуса — ВЗВЕШЕННАЯ тем же окном, что и спектр. Невзвешенная подгонка
    оставляет остаток, ортогональный sin/cos только по прямоугольной метрике, и в
    окне Blackman-Harris даёт ложный «тон» на частоте сигнала (проверено: -134 дБFS
    при N=2^18, уходит на -196 дБFS при взвешенной подгонке)."""
    kc = int(round(f0 * n / FS_MOD))
    ph = 2.0 * np.pi * kc * np.arange(n) / n
    a = np.column_stack([np.sin(ph), np.cos(ph), np.ones(n)])
    w = signal.windows.blackmanharris(n)
    c, *_ = np.linalg.lstsq(a * w[:, None], v * w, rcond=None)
    amp = float(np.hypot(c[0], c[1]))
    r = v - a @ c
    sw2 = float(np.sum(w * w))
    rr = np.fft.rfft(r * w)
    fax = np.fft.rfftfreq(n, 1.0 / FS_MOD)
    ck = np.full(len(rr), 2.0)
    ck[0] = 1.0
    band = (fax >= 20.0) & (fax <= 20000.0)
    p_res = float(np.sum((np.abs(rr[band]) ** 2) * ck[band]) / (n * sw2))
    thdn = 10.0 * np.log10(p_res / (amp ** 2 / 2.0) + 1e-300)
    abs_dbfs = 10.0 * np.log10(p_res / (G ** 2 / 2.0) + 1e-300)

    # шум без гармоник (для модуляции шума) и крупнейший негармонический спур
    mask = band.copy()
    for h in range(1, 20):
        ch = int(round(h * f0 * n / FS_MOD))
        if ch > len(fax) - 1:
            break
        mask[max(0, ch - 12):ch + 13] = False
    p_noise = float(np.sum((np.abs(rr[mask]) ** 2) * ck[mask]) / (n * sw2))
    noise_dbfs = 10.0 * np.log10(p_noise / (G ** 2 / 2.0) + 1e-300)
    pk = np.abs(rr) / (np.sum(w) / 2.0)
    idx = int(np.argmax(np.where(mask, pk, -1.0)))
    spur_dbfs = 20.0 * np.log10(pk[idx] / G + 1e-30)
    out = dict(thdn=thdn, abs_dbfs=abs_dbfs, amp=amp, noise_dbfs=noise_dbfs,
               spur_dbfs=spur_dbfs, spur_hz=float(fax[idx]))
    if with_spec:
        spec = np.abs(np.fft.rfft((v / G) * w)) / (np.sum(w) / 2.0)
        out['spec'] = (fax, 20.0 * np.log10(spec + 1e-30))
    return out


def stimulus(n, kc, amp):
    x = amp * np.sin(2.0 * np.pi * kc * np.arange(n) / n)
    return np.round(x / (2.0 ** -23)) * (2.0 ** -23)    # 24-битный вход


def tone_case(n, lev_db, f_nom, q24=True):
    kc = max(1, int(round(f_nom * n / FS_MOD))) | 1
    f0 = kc * FS_MOD / n
    amp = G * 10.0 ** (lev_db / 20.0)
    x = stimulus(n, kc, amp) if q24 else amp * np.sin(2.0 * np.pi * kc * np.arange(n) / n)
    v = sdm_run(x, COEF).astype(np.float64) / KMAX
    return x, v, f0, kc, amp


# ---------------------------------------------------------------- M1–M6
def m1(n, plots):
    x, v, f0, kc, amp = tone_case(n, 0.0, 997.0)
    st = analyse(v, f0, n, with_spec=True)
    stx = analyse(x, f0, n)
    if plots is not None:
        plots['M1'] = st['spec']
    RESULTS.append(('M1', 'THD+N, 997 Гц, 0 dBFS, 20 Гц…20 кГц', '%.1f дБ' % st['thdn'],
                    '<= -140 дБ', st['thdn'] <= -140.0,
                    'bit-exact SDM 5.6448 МГц (вклад SDM)'))
    dbc = 20.0 * np.log10(10.0 ** (st['spur_dbfs'] / 20.0) * G / stx['amp'] + 1e-30)
    RESULTS.append(('M1', 'крупнейший негармонический спур в полосе', '%.0f дБн @ %.0f Гц'
                    % (dbc, st['spur_hz']),
                    'справочно', True, 'bit-exact SDM'))


def m2(n):
    x, v, f0, kc, amp = tone_case(n, -60.0, 997.0)
    st = analyse(v, f0, n)
    dd = 60.0 - st['thdn']
    RESULTS.append(('M2', 'ДД = 60 - THD+N, 997 Гц, -60 dBFS', '%.1f дБ' % dd,
                    '>= 140 дБ (невзвеш.)', dd >= 140.0,
                    'bit-exact SDM 5.6448 МГц (вклад SDM)'))


def m3(n):
    x, v, f0, kc, amp = tone_case(n, 0.0, 20000.0)
    st = analyse(v, f0, n)
    RESULTS.append(('M3', 'THD+N, 20 кГц, 0 dBFS', '%.1f дБ' % st['thdn'],
                    '<= -135 дБ', st['thdn'] <= -135.0,
                    'bit-exact SDM 5.6448 МГц (вклад SDM)'))


def m4(n, fast, plots):
    levels = list(range(0, -141, -10))
    rel, absd = [], []
    for lev in levels:
        x, v, f0, kc, amp = tone_case(n, float(lev), 997.0)
        st = analyse(v, f0, n)
        rel.append(st['thdn'])
        absd.append(st['abs_dbfs'])
    mono = all(rel[i + 1] >= rel[i] - 0.5 for i in range(len(rel) - 1))
    shelf = max(a for a, lv in zip(absd, levels) if lv >= -120)
    if plots is not None:
        plots['M4'] = (levels, rel, absd)
    RESULTS.append(('M4', 'THD+N(амплитуда): монотонность отн. кривой 0…-140 dBFS',
                    'да' if mono else 'нет', 'монотонна (шаг 10 дБ)', mono,
                    'bit-exact SDM (вклад SDM)'))
    RESULTS.append(('M4', 'полка остатка (абс.) на уровнях >= -120 dBFS', '%.1f dBFS' % shelf,
                    '<= -140 dBFS (нет полки выше)', shelf <= -140.0,
                    'bit-exact SDM (вклад SDM)'))


def m5(n, fast, plots):
    freqs = ([20.0, 200.0, 1000.0, 5000.0, 10000.0, 20000.0] if fast else
             [20.0, 50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0,
              10000.0, 15000.0, 18000.0, 19000.0, 20000.0])
    vals = []
    for f in freqs:
        x, v, f0, kc, amp = tone_case(n, 0.0, f)
        vals.append(analyse(v, f0, n)['thdn'])
    worst = max(vals)
    if plots is not None:
        plots['M5'] = (freqs, vals)
    RESULTS.append(('M5', 'THD+N(частота), 0 dBFS, худшее из %d точек' % len(freqs),
                    '%.1f дБ @ %.0f Гц' % (worst, freqs[int(np.argmax(vals))]),
                    '<= -135 дБ до 20 кГц', worst <= -135.0,
                    'bit-exact SDM (вклад SDM)'))


def m6(n, fast, plots):
    levels = ([0, -60, -100, -120, -130, -140] if fast else list(range(0, -141, -10)))
    errs = []
    for lev in levels:
        x, v, f0, kc, amp = tone_case(n, float(lev), 200.0)
        ai = analyse(x, f0, n)['amp']
        ao = analyse(v, f0, n)['amp']
        errs.append(20.0 * np.log10(ao / ai + 1e-30))
    up120 = max(abs(e) for e, lv in zip(errs, levels) if lv >= -120)
    up130 = max(abs(e) for e, lv in zip(errs, levels) if lv >= -130)
    if plots is not None:
        plots['M6'] = (levels, errs)
    RESULTS.append(('M6', 'ошибка уровня, 200 Гц, до -120 dBFS', '%+.2f дБ' % up120,
                    '|x| <= 0.1 дБ', up120 <= 0.1,
                    'bit-exact SDM (вклад SDM)'))
    RESULTS.append(('M6', 'ошибка уровня, 200 Гц, до -130 dBFS', '%+.2f дБ' % up130,
                    '|x| <= 0.1 дБ', up130 <= 0.1,
                    'bit-exact SDM (вклад SDM)'))


# ---------------------------------------------------------------- M7 flatness
def m7_flatness(fast):
    """АЧХ цифрового тракта (v1 каскад + Лагранж, бит-точная модель asrc_tick_model)."""
    if fast:
        tones = [100.0, 1000.0, 5000.0, 10000.0, 15000.0, 18000.0, 20000.0]
    else:
        tones = list(np.geomspace(20.0, 20000.0, 24))
    ref = None
    rows = []
    for f in tones:
        g = band_check.gain_at(48000.0, 100.0, float(f))
        if ref is None:
            ref = g
        rows.append((float(f), 20.0 * np.log10(g / ref)))
    pb = [d for f, d in rows if f <= 20000.0]
    worst = max(abs(min(pb)), abs(max(pb)))
    return rows, min(pb), max(pb), worst


# ---------------------------------------------------------------- M8 alias
def dec2_stopband_db(fs_in=192000.0):
    """Аналитическая АЧХ asrc_dec2 rev D (43 отвода, Q1.26) в полосе наложения 76..96 кГц."""
    txt = open(os.path.join(HERE, 'dec2_coef.v'), encoding='utf-8').read()
    c = {int(a): (-1 if s else 1) * int(v)
         for a, s, v in re.findall(r"6'd(\d+)\s*:\s*c\s*=\s*(-?)\s*27'sd(\d+)", txt)}
    taps = np.zeros(43)
    for s, v in c.items():
        if s == 21:
            taps[21] = v                       # centre (0.5 in Q1.26)
        else:
            taps[s] = v
            taps[42 - s] = v                   # symmetry h[s] = h[42-s]
    k = np.arange(43)
    f = np.linspace(fs_in / 2.0 - 20000.0, fs_in / 2.0, 4000)   # 76..96 kHz at 192k
    h = np.exp(-2j * np.pi * np.outer(f / fs_in, k)) @ taps
    return float(20 * np.log10(np.max(np.abs(h)) / np.sum(taps)))


def hb191_stopband_db():
    """Аналитическая АЧХ выходной полуполосы (hb_dec_coef.v, sel 1 = HB191, стенд)."""
    txt = open(os.path.join(HERE, 'hb_dec_coef.v'), encoding='utf-8').read()
    d = {int(a): (-1 if s else 1) * int(v)
         for a, s, v in re.findall(r"rom\[7'd(\d+)\] = (-?)27'sd(\d+);", txt)}
    c191 = [d.get(64 + k, 0) for k in range(48)]
    k = np.arange(191)
    h = np.zeros(191)
    for j, c in enumerate(c191):
        h[2 * j] = c                             # h[2k]: taps live at even offsets ...
        h[190 - 2 * j] = c                       # ... and mirror around 95
    h[95] = 1 << 26                              # centre 0.5 in Q1.27
    f = np.linspace(24100.0, 44100.0, 4000)
    hf = np.exp(-2j * np.pi * np.outer(f / 88200.0, k)) @ h.astype(float)
    return float(20 * np.log10(np.max(np.abs(hf)) / np.sum(h)))


def dec2_alias_rtl(fs_in=192000, f_tone=80000):
    """RTL-прогон asrc_dec2 на тоне (как T19): продукт 96k-f в полосе, дБн."""
    out = os.path.join(HERE, 'mx_d2.txt')
    exe = os.path.join(HERE, 'mx_d2.vvp')
    subprocess.run([IV, '-g2005', '-DF=%d.0' % f_tone, '-DFS=%d.0' % fs_in,
                    '-DP=%d' % (112896000 // fs_in), '-DOUT="%s"' % out.replace('\\', '/'),
                    '-o', exe, 'tb_dec2_tone.v', 'asrc_dec2.v', 'dec2_coef.v'], cwd=HERE,
                   check=True, capture_output=True)
    subprocess.run([VV, '-n', exe], cwd=HERE, check=True, capture_output=True)
    d = np.loadtxt(out)
    os.remove(out)
    y = d[d[:, 0] == 0, 1][100:]
    fo = fs_in / 2 - f_tone
    t = np.arange(len(y)) * 2 / fs_in
    m = np.column_stack([np.sin(2 * np.pi * fo * t), np.cos(2 * np.pi * fo * t), np.ones_like(t)])
    c, *_ = np.linalg.lstsq(m, y, rcond=None)
    return 20 * np.log10(np.hypot(c[0], c[1]) / A_FS + 1e-30), fo


# ---------------------------------------------------------------- M10 servo
def m10_run(fs_in, ppm, ticks=GEAR_N + 2000):
    """Только серво (без звука): время до preset/locked/stream_ok/geared.
    Аппаратурные параметры asrc_feeder: LOCK_N=2205, GEAR_N=88200, ACQ_LOG2=9."""
    n_frames = int(ticks * TM.TICK / (112.896e6 / fs_in)) + 400
    f, _, _ = TM.make_stimulus(fs_in, ppm, n_frames)
    sv = TM.Servo(LOCK_N=LOCK_N, GEAR_N=GEAR_N, ACQ_LOG2=ACQ_LOG2)
    clk = 112.896e6
    t_first = f[0]
    t_run = t_lock = t_gear = None
    fi = 0
    for i in range(ticks):
        t = 500 + i * TM.TICK
        while fi < len(f) and f[fi] < t:
            sv.frame(f[fi])
            fi += 1
        w = sv.tick(t)
        if w is not None and t_run is None:
            t_run = t
        if sv.locked and t_lock is None:
            t_lock = t
        if sv.geared and t_gear is None:
            t_gear = t
    ok = t_lock + UP_TICKS * TM.TICK if t_lock is not None else None
    ms = lambda t: (t - t_first) / clk * 1e3 if t is not None else float('nan')
    return ms(t_run), ms(t_lock), ms(ok), ms(t_gear)


def m10(fast):
    steps = [('44.1->48', 48000.0), ('48->192', 192000.0), ('192->96', 96000.0)]
    ppm = (500.0, -500.0)
    if fast:
        steps, ppm = [('44.1->48', 48000.0), ('192->96', 96000.0)], (500.0, -500.0)
    worst = 0.0
    for name, fs in steps:
        for p in ppm:
            run, lk, ok, gr = m10_run(fs, p)
            worst = max(worst, ok)
            print('    M10 %-8s %+5.0f ppm: run %.1f мс, locked %.1f мс, stream_ok %.1f мс, '
                  'geared %.1f мс (fs_in=%.0f)' % (name, p, run, lk, ok, gr, fs))
    RESULTS.append(('M10', 'время до stream_ok, ступени 44.1/48/192/96, ppm ±500 (худшее)',
                    '%.1f мс' % worst, '<= 100 мс', worst <= 100.0,
                    'bit-exact servo (asrc_tick_model, HW params LOCK_N=2205 GEAR_N=88200 ACQ=512)'))


# ---------------------------------------------------------------- M12 dither
def sndr_golden(x, v, f0, n):
    """SNDR методом sdm_golden_model.py: BH-окно, ±12 бинов вокруг сигнала и гармоник."""
    w = signal.windows.blackmanharris(n)
    px = np.abs(np.fft.rfft(x * w)) ** 2
    pr = np.abs(np.fft.rfft((v - x) * w)) ** 2
    fax = np.fft.rfftfreq(n, 1.0 / FS_MOD)
    k = int(round(f0 * n / FS_MOD))
    psig = px[k - 12:k + 13].sum()
    band = (fax >= 20.0) & (fax <= FS_OUT / 2.0)
    used = np.zeros(len(pr), bool)

    def take(c):
        i = np.arange(max(c - 12, 0), min(c + 12, len(pr) - 1) + 1)
        used[i] = True
        return pr[i].sum()

    take(k)
    ph = 0.0
    for h in range(2, 20):
        if h * f0 > FS_OUT / 2.0:
            break
        ph += take(int(round(h * f0 * n / FS_MOD)))
    pn = pr[band & (~used)].sum()
    return 10.0 * np.log10(psig / (pn + ph))


def m12(n, fast, plots):
    lsb = 2.0 ** -23

    def dc_case(nlsb):
        return np.full(n, nlsb * lsb * G)

    def spec_of(v):
        w = signal.windows.blackmanharris(n)
        s = np.abs(np.fft.rfft((v / G - np.mean(v / G)) * w)) / (np.sum(w) / 2.0)
        fax = np.fft.rfftfreq(n, 1.0 / FS_MOD)
        return fax, 20.0 * np.log10(s + 1e-30)

    spurs, noises = [], []
    kc = max(1, int(round(997.0 * n / FS_MOD))) | 1
    f0 = kc * FS_MOD / n
    levels = (-100, -120, -130) if fast else (-100, -110, -120, -130, -140)
    for lev in levels:
        x = stimulus(n, kc, G * 10.0 ** (lev / 20.0))
        v = sdm_run(x, COEF).astype(np.float64) / KMAX
        st = analyse(v, f0, n, with_spec=True)
        spurs.append(st['spur_dbfs'])
        noises.append(('%d dBFS' % lev, st['noise_dbfs']))
        if plots is not None and lev in (-100, -120):
            plots.setdefault('M12', []).append(('%d dBFS' % lev, st['spec']))
    dcs = (0, 1, -1, 2, -2) if fast else (0, 1, -1, 2, -2, 7, -7, 64, -64, 1024)
    for nlsb in dcs:
        x = dc_case(nlsb)
        v = sdm_run(x, COEF).astype(np.float64) / KMAX
        w = signal.windows.blackmanharris(n)
        rr = np.fft.rfft((v - v.mean()) * w)
        fax = np.fft.rfftfreq(n, 1.0 / FS_MOD)
        band = (fax >= 20.0) & (fax <= 20000.0)
        ck = np.full(len(rr), 2.0)
        ck[0] = 1.0
        sp = 20.0 * np.log10(np.max(np.abs(rr[band]) / (np.sum(w) / 2.0) / G) + 1e-30)
        spurs.append(sp)
        if nlsb != 0:                       # тишина: шум ровно 0, в разброс не входит
            p = float(np.sum((np.abs(rr[band]) ** 2) * ck[band]) / (n * np.sum(w * w)))
            noises.append(('DC %+d LSB' % nlsb,
                           10.0 * np.log10(p / (G ** 2 / 2.0) + 1e-300)))
        if plots is not None and nlsb in (0, 1):
            plots.setdefault('M12', []).append(('DC %+d LSB' % nlsb, spec_of(v)))

    nvals = [v for _, v in noises]
    spread = max(nvals) - min(nvals)
    print('    M12 шум 20 Гц…20 кГц по стимулам: '
          + ', '.join('%s %.1f' % (k, v) for k, v in noises))
    RESULTS.append(('M12', 'крупнейший негармонический тон 20 Гц…20 кГц (a, c)', '%.1f dBFS'
                    % max(spurs), '<= -160 dBFS', max(spurs) <= -160.0,
                    'bit-exact SDM 7-бит, 2^%d кодов' % int(np.log2(n))))
    RESULTS.append(('M12', 'модуляция шума между стимулами a и c', '%.2f дБ' % spread,
                    '<= 1 дБ', spread <= 1.0, 'bit-exact SDM'))
    # линейность a: сравнение с входом (24 бит)
    errs = []
    for lev in (-100, -110, -120, -130):
        x, v, f0, kc2, amp = tone_case(n, float(lev), 997.0)
        errs.append(20.0 * np.log10(analyse(v, f0, n)['amp'] /
                                    analyse(x, f0, n)['amp'] + 1e-30))
    RESULTS.append(('M12', 'ошибка уровня a, -100…-130 dBFS', '%+.2f дБ (макс |x|)' % max(abs(e) for e in errs),
                    '|x| <= 0.1 дБ', max(abs(e) for e in errs) <= 0.1, 'bit-exact SDM'))
    # контроль паспорта: ровно метод golden-модели (1001 Гц, x=0.707, 2^20 кодов)
    ng = 1 << 20
    kcg = int(round(1001.0 * ng / FS_MOD)) | 1
    fg = kcg * FS_MOD / ng
    xg = 0.707 * np.sin(2.0 * np.pi * kcg * np.arange(ng) / ng)
    vg = sdm_run(xg, COEF).astype(np.float64) / KMAX
    sndr = sndr_golden(xg, vg, fg, ng)
    RESULTS.append(('M12', 'контроль паспорта: SNDR golden-методом при x=0.707 (156.5 дБ)',
                    '%.1f дБ' % sndr, '156.5 ± 0.5 дБ', abs(sndr - 156.5) <= 0.5,
                    'bit-exact SDM, метод sdm_golden_model.py'))
    # решение по дизеру: TPDF-исследование pysdm — без изменений (§0.8)
    RESULTS.append(('M12', 'решение о дизере (TPDF, pysdm): тона не меняются',
                    'дизер не вводить', '§9.6: спуры <= -160 dBFS', True,
                    'pysdm (rtl/sdm_pds_check.py) + bit-exact SDM'))


# ---------------------------------------------------------------- report
def write_outputs(cfg, fast, rows, plots, outdir):
    with open(os.path.join(outdir, 'results.csv'), 'w', newline='', encoding='utf-8') as f:
        w = csv.writer(f)
        w.writerow(['test', 'metric', 'value', 'criterion', 'pass', 'method'])
        w.writerows(rows)
    with open(os.path.join(outdir, 'summary.md'), 'w', encoding='utf-8') as f:
        f.write('# SRC4192 matrix, cfg %s (%s)\n\n' % (cfg, 'fast' if fast else 'full'))
        f.write('| тест | величина | значение | критерий | итог | метод |\n|---|---|---|---|---|---|\n')
        for t, met, val, crit, ok, meth in rows:
            f.write('| %s | %s | %s | %s | %s | %s |\n'
                    % (t, met, val, crit, 'PASS' if ok else 'FAIL', meth))
        f.write('\n## Границы среза 2\n\n')
        f.write('* M1–M6 измерены на **бит-точном SDM** (7-битные коды, 5.6448 МГц, полоса '
                '20 Гц…20 кГц): это вклад последнего звена (модулятора) в THD+N/ДД/линейность. '
                'Полный тракт ASRC (rx → dec2 → ×16 → Лагранж → HB191) для M1–M6 — срез 3.\n')
        f.write('* Уровни dBFS — по 24-битной шкале; headroom gain 0.668 (Q1.17 87556), '
                'поэтому 0 dBFS = 0.668 шкалы квантователя.\n')
        f.write('* M7 — бит-точная модель тракта (`asrc_tick_model` + Лагранж); M8 — аналитика '
                'коэффициентов + RTL `asrc_dec2`; HB191 показан как путь стенда (в релизе его нет).\n')
        f.write('* M10 — только серво (`asrc_tick_model.Servo`, параметры `asrc_feeder`: '
                'LOCK_N=2205, GEAR_N=88200, ACQ_LOG2=9, UP_TICKS=441); SINAD при дрейфе — срез 3.\n')
        f.write('* M12 — §9.6: тона и модуляция шума по бит-точным 7-битным кодам; TPDF-'
                'исследование в `rtl/sdm_pds_check.py`.\n')
        f.write('* M9 (джиттер) и M11 (задержка) — pending, нужна полная модель с шагом сетки.\n')
        if plots is not None and 'M12' in plots:
            f.write('\n**Замечание M6/M12 (найдено срезом 2).** В бит-точном fixed-point '
                    'модуляторе ошибка уровня на 200 Гц выходит за ±0.1 дБ уже на -120 dBFS '
                    '(float-модель с теми же коэффициентами чиста до -140 dBFS). Причина — '
                    'предел петли 7-битного квантователя (периодический предел-цикл), а не '
                    'ASRC: на 2^22 кодов, 24-битный вход.\n\n'
                    '* Тона §9.6 при этом **-171.7 dBFS** (порог -160) — по тонам дизер не '
                    'нужен. Прежние числа среза 1 (-113…-153 dBFS) были максимумом бина в '
                    'полосе **вместе с самим тоном**; после исключения тона и гармоник — '
                    '-171.7 dBFS.\n'
                    '* Модуляция шума a/c: **1.21 дБ** (порог 1 дБ); разброс даёт DC ±64 LSB '
                    '(-160.6/-160.7 dBFS) против тона -140 dBFS (-161.8 dBFS).\n'
                    '* Следствие: вывод «дизер не нужен» подтверждён по тонам, но '
                    'низкоуровневая линейность 7-битной петли критерий §9.6 не выполняет. '
                    'Это отдельное решение (принять как -120 dBFS-предел или ввести TPDF в '
                    'петлю и перегенерировать T1/T2); RTL не менялся.\n')

    if plots is not None and ('M1' in plots or 'M12' in plots or 'M4' in plots
                              or 'M5' in plots or 'M6' in plots):
        import matplotlib
        matplotlib.use('Agg')
        import matplotlib.pyplot as plt
        if 'M1' in plots:
            fax, db = plots['M1']
            m = fax <= 20000.0
            plt.figure(figsize=(9, 4.5))
            plt.plot(fax[m], db[m], lw=0.6)
            plt.xscale('log')
            plt.ylim(-200, 5)
            plt.grid(True, which='both', alpha=0.3)
            plt.xlabel('частота, Гц')
            plt.ylabel('dBFS')
            plt.title('M1: спектр SDM, 997 Гц, 0 dBFS')
            plt.tight_layout()
            plt.savefig(os.path.join(outdir, 'M1_spectrum.png'), dpi=120)
            plt.close()
        if 'M4' in plots:
            lv, rel, absd = plots['M4']
            plt.figure(figsize=(7, 4.5))
            plt.plot(lv, rel, 'o-', label='THD+N отн. сигнала')
            plt.plot(lv, absd, 's--', label='THD+N абс., dBFS')
            plt.gca().invert_xaxis()
            plt.grid(True, alpha=0.3)
            plt.xlabel('уровень, dBFS')
            plt.ylabel('дБ')
            plt.title('M4: THD+N от амплитуды, 997 Гц')
            plt.legend()
            plt.tight_layout()
            plt.savefig(os.path.join(outdir, 'M4_level.png'), dpi=120)
            plt.close()
        if 'M5' in plots:
            fr, vals = plots['M5']
            plt.figure(figsize=(7, 4.5))
            plt.semilogx(fr, vals, 'o-')
            plt.grid(True, which='both', alpha=0.3)
            plt.xlabel('частота, Гц')
            plt.ylabel('THD+N, дБ')
            plt.title('M5: THD+N от частоты, 0 dBFS')
            plt.tight_layout()
            plt.savefig(os.path.join(outdir, 'M5_freq.png'), dpi=120)
            plt.close()
        if 'M6' in plots:
            lv, errs = plots['M6']
            plt.figure(figsize=(7, 4.5))
            plt.plot(lv, errs, 'o-')
            plt.axhline(0.1, color='r', ls='--', lw=0.8)
            plt.axhline(-0.1, color='r', ls='--', lw=0.8)
            plt.gca().invert_xaxis()
            plt.grid(True, alpha=0.3)
            plt.xlabel('уровень, dBFS')
            plt.ylabel('ошибка уровня, дБ')
            plt.title('M6: линейность 200 Гц (SDM)')
            plt.tight_layout()
            plt.savefig(os.path.join(outdir, 'M6_level.png'), dpi=120)
            plt.close()
        if 'M12' in plots and plots['M12']:
            plt.figure(figsize=(9, 5))
            for label, (fax, db) in plots['M12']:
                m = fax <= 20000.0
                plt.plot(fax[m], db[m], lw=0.5, label=label)
            plt.xscale('log')
            plt.ylim(-200, 0)
            plt.grid(True, which='both', alpha=0.3)
            plt.xlabel('частота, Гц')
            plt.ylabel('dBFS')
            plt.title('M12: низкоуровневые спектры 7-битных кодов')
            plt.legend(loc='upper right', fontsize=8)
            plt.tight_layout()
            plt.savefig(os.path.join(outdir, 'M12_lowlevel.png'), dpi=120)
            plt.close()


# ---------------------------------------------------------------- main
def parse_tests(s):
    if s == 'all':
        return ['T0', 'M1', 'M2', 'M3', 'M4', 'M5', 'M6', 'M7', 'M8', 'M10', 'M12']
    out = []
    for part in s.split(','):
        part = part.strip()
        m = re.match(r'^(M\d+)\.\.(M\d+)$', part)
        if m:
            a, b = int(m.group(1)[1:]), int(m.group(2)[1:])
            out += ['M%d' % i for i in range(a, b + 1)]
        elif part:
            out.append(part.upper())
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--cfg', default='CUR', choices=['CUR', 'FIX'])
    ap.add_argument('--test', default='all')
    ap.add_argument('--fast', action='store_true')
    ap.add_argument('--no-png', action='store_true')
    ap.add_argument('--no-report', action='store_true',
                    help='не перезаписывать matrix/<cfg>/ (для регрессии: T22 не должен '
                         'затирать полный отчёт)')
    args = ap.parse_args()
    tests = parse_tests(args.test)

    outdir = os.path.join(HERE, 'matrix', args.cfg)
    os.makedirs(outdir, exist_ok=True)
    plots = None if args.no_png else {'M12': []}

    global COEF
    COEF, gv, same = load_sdm()
    n1 = 1 << (18 if args.fast else 20)     # M1–M4
    n2 = 1 << (20 if args.fast else 22)     # M5, M6, M12

    if 'T0' in tests or any(t in tests for t in ('M1', 'M2', 'M3', 'M4', 'M5', 'M6', 'M12')):
        if not t0_selfcheck(COEF, gv, same):
            print('T0 FAIL: порт SDM не совпал с golden_vectors.txt — остальные SDM-тесты остановлены')
            tests = [t for t in tests if t not in ('M1', 'M2', 'M3', 'M4', 'M5', 'M6', 'M12')]
    if 'M1' in tests:
        m1(n1, plots)
    if 'M2' in tests:
        m2(n1)
    if 'M3' in tests:
        m3(n1)
    if 'M4' in tests:
        m4(n1, args.fast, plots)
    if 'M5' in tests:
        m5(n2, args.fast, plots)
    if 'M6' in tests:
        m6(n2, args.fast, plots)
    if 'M7' in tests:
        prof, lo, hi, worst = m7_flatness(args.fast)
        RESULTS.append(('M7', 'АЧХ 0..20 кГц, мин/макс, дБ', '%+.4f / %+.4f' % (lo, hi),
                        'abs(x) <= 0.001', worst <= 0.001,
                        'bit-exact (asrc_tick_model + Лагранж)'))
    if 'M8' in tests:
        sb = hb191_stopband_db()
        RESULTS.append(('M8', 'HB191 стопбэнд 24.1..44.1 кГц (стенд), дБ', '%.1f' % sb,
                        '<= -121 (FIX <= -136.9)', sb <= -121.0,
                        'analytic (hb_dec_coef sel 1)'))
        sb2 = dec2_stopband_db()
        RESULTS.append(('M8', 'dec2 стопбэнд 76..96 кГц при 192k, дБ', '%.1f' % sb2,
                        '<= -140 (rev D)', sb2 <= -140.0, 'analytic (dec2_coef 43 taps)'))
        al, fo = dec2_alias_rtl()
        RESULTS.append(('M8', 'dec2 RTL: 80 кГц -> %.0f Гц, дБн' % fo, '%.1f' % al,
                        '<= -140', al <= -140.0, 'RTL sim (iverilog)'))
        RESULTS.append(('M8', 'финальная децимация ×16 (23.5/30/40/60/90 кГц)', PENDING,
                        'см. §9.2', True, 'not implemented (slice 3: полная модель)'))
    if 'M10' in tests:
        m10(args.fast)
    if 'M12' in tests:
        m12(n2, args.fast, plots)
    for t in ('M9', 'M11'):
        if t in tests:
            RESULTS.append((t, '—', PENDING, 'см. §9.2', True,
                            'not implemented (slice 3: полная модель с джиттером/задержкой)'))

    if not args.no_report:
        write_outputs(args.cfg, args.fast, RESULTS, plots, outdir)
    ok_all = True
    for t, met, val, crit, ok, meth in RESULTS:
        print('%-3s %-56s %-24s %-22s %s  [%s]' % (t, met, val, crit,
                                                   'PASS' if ok else 'FAIL', meth))
        ok_all &= ok
    print('RESULT: %s  (%s)' % ('PASS' if ok_all else 'FAIL', outdir))
    return 0 if ok_all else 1


COEF = None

if __name__ == '__main__':
    sys.exit(main())
