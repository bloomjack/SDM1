# -*- coding: utf-8 -*-
"""pcm_mon RTL check (T18): CIC32 -> HB63 -> HB191 on one shared multiplier.

The RTL is compared against an integer model built from the same hb_dec_coef.v ROM
with the same arithmetic: y = (x_centre<<26 + sum c[k]*(x[n-2k]+x[n-L+1+2k]) + 2^26) >> 27,
26-bit saturation per stage, 24-bit saturation at the output.  Any window, centre,
queue-order or rounding mistake breaks the bit-exact comparison - the same class of bug
that made hb_dec.v/hb_dec1.v fail (missing centre, 27-bit coefficient in an 18-bit port).

Modes (one iverilog build, three runs):
  dc    constant +FS on L / -FS on R -> output must equal the input exactly (settled pairs)
  imp   single impulse on L           -> all pairs bit-exact vs the model, R stays 0
  tone  997 Hz on L, 19 kHz on R      -> all pairs bit-exact, plus gain and SINAD

Run:  python chk_pcm_mon.py
"""
import os
import re
import subprocess
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
IVERILOG = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else __import__('shutil').which('iverilog')
VVP = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else __import__('shutil').which('vvp')
FS_IN = 176400.0


def load_rom():
    txt = open(os.path.join(HERE, 'hb_dec_coef.v'), encoding='utf-8').read()
    d = {}
    for base, sign, val in re.findall(r"rom\[7'd(\d+)\] = (-?)27'sd(\d+);", txt):
        d[int(base)] = (-1 if sign else 1) * int(val)
    return [d[k] for k in range(16)], [d[64 + k] for k in range(48)]


C63, C191 = load_rom()


def sat(v, bits):
    lim = (1 << (bits - 1)) - 1
    return max(-lim - 1, min(lim, v))


def stage(x, c, L):
    """Halfband decimator: odd input indices are the outputs, y = round(total / 2^27)."""
    ctr = (L - 1) // 2
    out = []
    for n in range(1, len(x), 2):
        total = (x[n - ctr] << 26) if n >= ctr else 0
        for k, ck in enumerate(c):
            a = x[n - 2 * k] if n >= 2 * k else 0
            b = x[n - (L - 1) + 2 * k] if n >= (L - 1) - 2 * k else 0
            total += ck * (a + b)
        out.append(sat((total + (1 << 26)) >> 27, 26))
    return out


def model(x):
    """176.4 kHz channel -> 44.1 kHz channel (24-bit saturated)."""
    u = stage(x, C63, 63)
    v = stage(u, C191, 191)
    return [sat(y, 24) for y in v]


def build():
    r = subprocess.run([IVERILOG, '-g2005', '-o', 't_pcm_mon.vvp', 'pcm_mon.v',
                        'hb_dec_coef.v', 'tb_pcm_mon.v'], cwd=HERE,
                       capture_output=True, text=True)
    if r.returncode != 0:
        print('iverilog FAILED:\n' + (r.stderr or '')[-2000:])
        return False
    return True


def run(mode, frames):
    fin = os.path.join(HERE, 'pcm_mon_in_%s.txt' % mode)
    fout = os.path.join(HERE, 'pcm_mon_out_%s.txt' % mode)
    with open(fin, 'w', encoding='ascii', newline='\n') as f:
        for ch, v in frames:
            f.write('%d %d\n' % (ch, v))
    r = subprocess.run([VVP, '-n', 't_pcm_mon.vvp', '+IN=' + fin, '+OUT=' + fout],
                       cwd=HERE, capture_output=True, text=True, timeout=1800)
    out = (r.stdout or '') + (r.stderr or '')
    if 'RESULT: DONE' not in out:
        print(out[-2000:])
        return None, out
    pairs = []
    for line in open(fout, encoding='ascii'):
        if line.strip():
            a, b = line.split()
            pairs.append((int(a), int(b)))
    return pairs, out


def sinad_db(y, f0):
    y = np.asarray(y, dtype=float)
    t = np.arange(len(y)) / 44100.0
    A = np.column_stack([np.sin(2 * np.pi * f0 * t), np.cos(2 * np.pi * f0 * t), np.ones_like(t)])
    c, *_ = np.linalg.lstsq(A, y, rcond=None)
    sig = A[:, :2] @ c[:2]
    err = y - sig
    amp = float(np.hypot(c[0], c[1]))
    return 10 * np.log10(np.sum(sig ** 2) / np.sum(err ** 2)), amp


def main():
    if not build():
        print('RESULT: FAIL')
        return 1
    ok = True

    # ---- dc: exactly the input level once both windows are full ------------------
    nch = 800
    frames = []
    for n in range(nch):
        frames += [(0, 1048576), (1, -1572864)]
    pairs, out = run('dc', frames)
    if pairs is None:
        print('RESULT: FAIL')
        return 1
    tail = pairs[-100:]
    bad = sum((a != 1048576) + (b != -1572864) for a, b in tail)
    print('dc  : %d pairs, last 100 pairs off-level: %d  (L=%d, R=%d)' %
          (len(pairs), bad, tail[-1][0], tail[-1][1]))
    ok &= (bad == 0)

    # ---- impulse: bit-exact against the integer model ---------------------------
    nch = 800
    xl = [0] * nch
    xl[100] = 1 << 20
    frames = []
    for n in range(nch):
        frames += [(0, xl[n]), (1, 0)]
    pairs, out = run('imp', frames)
    if pairs is None:
        print('RESULT: FAIL')
        return 1
    ml, mr = model(xl), model([0] * nch)
    ncmp = min(len(pairs), len(ml))
    dl = sum(pairs[i][0] != ml[i] for i in range(ncmp))
    dr = sum(pairs[i][1] != mr[i] for i in range(ncmp))
    print('imp : %d pairs, %d compared, L mismatches %d, R non-zero %d' %
          (len(pairs), ncmp, dl, dr))
    ok &= (dl == 0 and dr == 0 and len(pairs) >= len(ml) - 2)

    # ---- tone: 997 Hz L, 19 kHz R; bit-exact + gain/SINAD ----------------------
    nch = 3072
    n = np.arange(nch)
    xl = np.round(0.5 * ((1 << 23) - 1) * np.sin(2 * np.pi * 997.0 * n / FS_IN)).astype(int)
    xr = np.round(0.5 * ((1 << 23) - 1) * np.sin(2 * np.pi * 19000.0 * n / FS_IN)).astype(int)
    frames = []
    for i in range(nch):
        frames += [(0, int(xl[i])), (1, int(xr[i]))]
    pairs, out = run('tone', frames)
    if pairs is None:
        print('RESULT: FAIL')
        return 1
    ml, mr = model(list(map(int, xl))), model(list(map(int, xr)))
    ncmp = min(len(pairs), len(ml))
    dl = sum(pairs[i][0] != ml[i] for i in range(ncmp))
    dr = sum(pairs[i][1] != mr[i] for i in range(ncmp))
    sl, al = sinad_db([p[0] for p in pairs[ncmp // 4:]], 997.0)
    sr, ar = sinad_db([p[1] for p in pairs[ncmp // 4:]], 19000.0)
    gl = 20 * np.log10(al / (0.5 * ((1 << 23) - 1)))
    gr = 20 * np.log10(ar / (0.5 * ((1 << 23) - 1)))
    print('tone: %d pairs, %d compared, L mismatches %d, R mismatches %d' %
          (len(pairs), ncmp, dl, dr))
    print('      L 997 Hz: %+0.4f dB, SINAD %.1f dB | R 19 kHz: %+0.4f dB, SINAD %.1f dB'
          % (gl, sl, gr, sr))
    ok &= (dl == 0 and dr == 0 and len(pairs) >= len(ml) - 2)
    ok &= (abs(gl) < 0.02 and abs(gr) < 0.02 and sl > 100.0 and sr > 100.0)

    print('RESULT: %s' % ('PASS' if ok else 'FAIL'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
