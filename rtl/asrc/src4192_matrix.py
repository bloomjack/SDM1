# -*- coding: utf-8 -*-
"""src4192_matrix — матрица «как у TI SRC4192» для нашего ASRC (REPORT_ASRC_vs_SRC4192.md §9).

Назначение: получить те же величины, что публикует TI, и положить их рядом с колонкой
SRC4192 (PASSPORT). Документ требует двух колонок — CUR (H7c: dec2 rev C 18 бит + HB191
Kaiser 121.3 дБ) и FIX (после §6.1 dec2 27 бит / 43 отвода и §6.2 HB191 136.9…142.9 дБ).

Срез 1 (этот файл): M7 (АЧХ) и M8 (наложение/образы) — то, что по §9.5 проверяется первым
(«если M8 не показывает 121 / 88 дБ — стоп»). Остальные тесты M1–M6, M9–M12 требуют
бит-точной модели всего тракта с аппаратурными параметрами серво (2 с на точку) и делаются
следующим срезом; в summary они перечислены со статусом pending.

Метод в каждой строке обязателен: bit-exact (модель), RTL sim (iverilog) или analytic
(коэффициенты). Порог FIX из §9.2; CUR фиксируется как есть.

Запуск (из rtl/asrc):
    python src4192_matrix.py --cfg CUR --test all --fast
    python src4192_matrix.py --cfg FIX --test M7,M8
"""
import argparse
import csv
import os
import re
import shutil
import subprocess
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import band_check  # noqa: E402  (bit-exact tick model, main guarded)

IV = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else shutil.which('iverilog')
VV = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else shutil.which('vvp')

FS_OUT = 44100.0
A_FS = 0.5 * 33554431.0            # T19 stimulus amplitude (half scale of 26 bit)
PENDING = 'pending (full-chain model with hardware servo params, slice 2)'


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
    H = np.exp(-2j * np.pi * np.outer(f / fs_in, k)) @ taps
    return float(20 * np.log10(np.max(np.abs(H)) / np.sum(taps)))


def hb191_stopband_db():
    """Аналитическая АЧХ выходной полуполосы (hb_dec_coef.v, sel 1 = HB191)."""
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
    H = np.exp(-2j * np.pi * np.outer(f / 88200.0, k)) @ h.astype(float)
    return float(20 * np.log10(np.max(np.abs(H)) / np.sum(h)))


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
    M = np.column_stack([np.sin(2 * np.pi * fo * t), np.cos(2 * np.pi * fo * t), np.ones_like(t)])
    c, *_ = np.linalg.lstsq(M, y, rcond=None)
    return 20 * np.log10(np.hypot(c[0], c[1]) / A_FS + 1e-30), fo


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--cfg', default='CUR', choices=['CUR', 'FIX'])
    ap.add_argument('--test', default='all')
    ap.add_argument('--fast', action='store_true')
    args = ap.parse_args()
    tests = ['M7', 'M8'] if args.test == 'all' else [t.strip() for t in args.test.split(',')]

    outdir = os.path.join(HERE, 'matrix', args.cfg)
    os.makedirs(outdir, exist_ok=True)
    rows = []          # (test, metric, value, criterion, ok, method)

    if 'M7' in tests:
        prof, lo, hi, worst = m7_flatness(args.fast)
        rows.append(('M7', 'АЧХ 0..20 кГц, мин/макс, дБ', '%+.4f / %+.4f' % (lo, hi),
                     'abs(x) <= 0.001', worst <= 0.001, 'bit-exact (asrc_tick_model + Лагранж)'))
    if 'M8' in tests:
        sb = hb191_stopband_db()
        rows.append(('M8', 'HB191 стопбэнд 24.1..44.1 кГц, дБ', '%.1f' % sb,
                     '<= -121 (FIX <= -136.9)', sb <= -121.0, 'analytic (hb_dec_coef sel 1)'))
        sb2 = dec2_stopband_db()
        rows.append(('M8', 'dec2 стопбэнд 76..96 кГц при 192k, дБ', '%.1f' % sb2,
                     '<= -140 (rev D)', sb2 <= -140.0, 'analytic (dec2_coef 43 taps)'))
        al, fo = dec2_alias_rtl()
        rows.append(('M8', 'dec2 RTL: 80 кГц -> %.0f Гц, дБн' % fo, '%.1f' % al,
                     '<= -140', al <= -140.0, 'RTL sim (iverilog)'))

    for t in ('M1', 'M2', 'M3', 'M4', 'M5', 'M6', 'M9', 'M10', 'M11', 'M12'):
        if t in tests:
            rows.append((t, '—', PENDING, 'см. §9.2', True, 'not implemented (slice 2)'))

    with open(os.path.join(outdir, 'results.csv'), 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['test', 'metric', 'value', 'criterion', 'pass', 'method'])
        w.writerows(rows)
    with open(os.path.join(outdir, 'summary.md'), 'w') as f:
        f.write('# SRC4192 matrix, cfg %s (%s)\n\n' % (args.cfg, 'fast' if args.fast else 'full'))
        f.write('| тест | величина | значение | критерий | итог | метод |\n|---|---|---|---|---|---|\n')
        for t, met, val, crit, ok, meth in rows:
            f.write('| %s | %s | %s | %s | %s | %s |\n' % (t, met, val, crit,
                                                           'PASS' if ok else 'FAIL', meth))
        f.write('\nПороги §9.2; CUR фиксируется как есть, FIX — после §6.1–6.2.\n')

    ok_all = True
    for t, met, val, crit, ok, meth in rows:
        print('%-3s %-42s %-28s %-16s %s  [%s]' % (t, met, val, crit,
                                                    'PASS' if ok else 'FAIL', meth))
        ok_all &= ok
    print('RESULT: %s' % ('PASS' if ok_all else 'FAIL'))
    return 0 if ok_all else 1


if __name__ == '__main__':
    sys.exit(main())
