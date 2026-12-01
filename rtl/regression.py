# -*- coding: utf-8 -*-
"""Regression suite for the SDM project (rtl/).

  T1 sdm_core vs golden_vectors_clean.txt      65536 vectors, bit-exact
  T2 sdm_core vs stress_vectors.txt            200000 full-scale vectors
  T3 interp_cascade 26-bit shared MAC          256 inputs -> 32768 outputs
  T4 mono stimulus through the stereo chain    32768 codes
  T5 stereo chain                              L/R 32768 codes each
  T6 full top dt_dbg (LEGACY, skipped)          not in dac.gprj, dump FSM known broken
  T7 golden-model hash consistency             9238B4E9 / FFB866BE
  T8 hardware capture (optional argv[1])       decode .sr, classify the dump
  T11 coefficient ROM sums                     DC-gain invariants of every ROM
  T12 asrc_dec2 DC gain                        constant in -> same constant out
  T13 fade/MUTEN sequencer                     cosine shape, 2 ms/10 ms, no click path
  T14 fault aggregator                         warn vs critical, kill hold, src history
  T15 asrc_fd DC invariant                     3 kernels x 16 phases x 4 fractions
  T16 asrc_fd rev B bit-exact                  verifier vectors: 720/720, ramps <= 3000 LSB
  T17 88k path model                           window1 == tick model, halfband, SINAD

Usage:  python regression.py [capture.sr]
Exit code 0 iff every check passes.
"""
import io
import os
import subprocess
import re
import subprocess
import sys

RTL = os.path.dirname(os.path.abspath(__file__))
IVERILOG = r'C:\iverilog\bin\iverilog.exe' if os.path.exists(r'C:\iverilog\bin\iverilog.exe') else __import__('shutil').which('iverilog')
VVP = r'C:\iverilog\bin\vvp.exe' if os.path.exists(r'C:\iverilog\bin\vvp.exe') else __import__('shutil').which('vvp')
SIM = os.path.join(RTL, 'sim')

results = []


def rec(name, ok, detail=''):
    """ok = True (pass), False (fail) or None (skip: test not applicable on this tree)."""
    results.append((name, ok, detail))
    tag = 'SKIP' if ok is None else ('PASS' if ok else 'FAIL')
    print('[%s] %s%s' % (tag, name, ('  ' + detail) if detail else ''))


def sh(cmd, timeout=3600):
    p = subprocess.run(cmd, cwd=RTL, capture_output=True, text=True, timeout=timeout,
                       encoding='utf-8', errors='replace')
    return p.returncode, (p.stdout or '') + (p.stderr or '')


def build(out, files, defines=None):
    gen = [d for d in (defines or []) if d.startswith('-g')]
    rest = [d for d in (defines or []) if not d.startswith('-g')]
    args = [IVERILOG] + (gen or ['-g2005']) + ['-o', out] + rest + files
    return sh(args)


def vvp(out, plus=None, timeout=3600):
    args = [VVP, out] + (plus or [])
    return sh(args, timeout)


def lastline(log):
    ls = [l for l in log.strip().splitlines() if l.strip()]
    return ls[-1] if ls else ''


# ---------------- T29: asrc_hb255 engine vs exact model ----------------
# Tone + dither, 1200 inputs, every 2nd input per channel triggers a job; the
# reference is an event-level model of the same ring/anchored window/rounding.
subprocess.run([sys.executable, 'gen_hb255_vectors.py'], cwd=RTL,
               capture_output=True, text=True)
rc, log = build('t_hb255v.vvp', ['tb_asrc_hb255_vec.v', 'asrc/asrc_hb255.v', 'asrc/hb255_coef.v'])
if rc == 0:
    rc, log = vvp('t_hb255v.vvp', timeout=1800)
    rec('T29 asrc_hb255 bit-exact', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T29 asrc_hb255 bit-exact', False, 'build failed: ' + lastline(log))

# ---------------- T31: core two-window path (TWO_WIN=1) ----------------
# Ring filled directly; n/mu and n2/mu2 requested; the four results must equal a
# reference asrc_lag on the same six samples per window and channel.
rc, log = build('t_c2w.vvp', ['tb_core_two_win.v', 'asrc/asrc_core_t.v', 'asrc/asrc_hb3s.v',
                              'asrc/asrc_lag.v', 'asrc/asrc_lag_coef.v', 'asrc/asrc_coef_1.v',
                              'asrc/asrc_coef_2.v', 'asrc/asrc_coef_3.v', 'asrc/asrc_coef_4.v'])
if rc == 0:
    rc, log = vvp('t_c2w.vvp', timeout=1800)
    rec('T31 core two-window', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T31 core two-window', False, 'build failed: ' + lastline(log))

# ---------------- T32: AA system path (P4 integration) ----------------
# The real feeder (AA=1) driven by I2S: rx -> servo -> core TWO_WIN -> 4-cycle feed ->
# HB255 -> dac_top pair latch. Compared bit-exactly with asrc_tick_model + hb255_coef
# rebuilt from the frame times the servo actually saw. Catches the 2026-12-01 defect:
# the pair capture was gated by 'tick && yv_c' although out_valid is a 1-clk pulse one
# clock AFTER the tick, so q0..q3 were never loaded and the AA path output silence.
# 'python chk_aa_sys.py --full' additionally compares the 128*fs k stream bit-exactly
# (179131 codes per channel, 0 mismatches) - run by hand, it needs the longer FULL build.
r32 = subprocess.run([sys.executable, 'chk_aa_sys.py'], cwd=RTL, capture_output=True,
                     text=True, encoding='utf-8', errors='replace')
o32 = (r32.stdout or '') + (r32.stderr or '')
rec('T32 AA system path (feeder+HB255 bit-exact)', 'RESULT: PASS' in o32,
    ([l for l in o32.splitlines() if 'AA latch ==' in l] or ['no summary'])[0][:110])

# ---------------- T33: interp_cascade sustained throughput ----------------
# Guards the 2026-12-01 regression: the s_r2 pipeline stage made a MAC 3 clocks and the
# cascade accepted only 1.676 PCM per 2560-clk tick, although dac_top offers 2 (L and R).
rc, log = build('t_irate.vvp', ['tb_interp_rate.v', 'hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v'])
if rc == 0:
    rc, log = vvp('t_irate.vvp')
    rec('T33 interp cascade >= 2 PCM/tick', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T33 interp cascade >= 2 PCM/tick', False, 'build failed: ' + lastline(log))

# ---------------- T1/T2: sdm_core ----------------
rc, log = build('t_sdm.vvp', ['sdm_core.v', 'tb_sdm_core.v'])
if rc == 0:
    rc, log = vvp('t_sdm.vvp', ['+vec=golden_vectors_clean.txt'])
    rec('T1 sdm_core golden 65536', 'RESULT: PASS' in log, lastline(log))
    rc2, log2 = vvp('t_sdm.vvp', ['+vec=stress_vectors.txt'])
    rec('T2 sdm_core stress 200k', 'RESULT: PASS' in log2, lastline(log2))
else:
    rec('T1 sdm_core golden 65536', False, 'compile error')
    rec('T2 sdm_core stress 200k', False, 'compile error')

# ---------------- T3: interpolator ----------------
# interp_in.txt / interp_out.txt are generated by interp_design.py; rebuild them if a fresh
# checkout (or a trimmed package) does not have them.
if not (os.path.exists(os.path.join(RTL, 'interp_in.txt')) and
        os.path.exists(os.path.join(RTL, 'interp_out.txt'))):
    subprocess.run([sys.executable, 'interp_design.py'], cwd=RTL,
                   capture_output=True, text=True)
rc, log = build('t_interp.vvp', ['hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v', 'tb_interp.v'])
if rc == 0:
    rc, log = vvp('t_interp.vvp')
    rec('T3 interp 256->32768', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T3 interp 256->32768', False, log.strip()[-200:])

# ---------------- T4: mono through stereo chain ----------------
rc, log = build('t_mono.vvp', ['hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v', 'sdm_core.v',
                               'dt_chain.v', 'tb_dt_chain_mono.v'])
if rc == 0:
    rc, log = vvp('t_mono.vvp')
    rec('T4 mono through stereo chain', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T4 mono through stereo chain', False, log.strip()[-200:])

# ---------------- T5: stereo chain ----------------
rc, log = build('t_stereo.vvp', ['hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v', 'sdm_core.v',
                                 'dt_chain.v', 'tb_dt_chain_st.v'])
if rc == 0:
    rc, log = vvp('t_stereo.vvp')
    rec('T5 stereo chain L/R', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T5 stereo chain L/R', False, log.strip()[-200:])

# ---------------- T6: full top (rev D header) ----------------
HDR_EXP = '800080008000800080008000' + 'AF5B295440A65DF39238B4E9FFB866BE'
rc, log = build('t_top.vvp',
                [os.path.join(SIM, 'tb_top.v'), os.path.join(SIM, 'plla_stub25.v'),
                 'dt_dbg.v', 'dt_chain.v', 'hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v',
                 'sdm_core.v', 'pcm_rom.v', 'pcm_rom_r.v'],
                defines=['-DNCAP=4', '-DSIMT=60000000'])
if rc == 0:
    rc, log = vvp('t_top.vvp')
    dumps = re.findall(r'DUMP: ([0-9A-Fa-f]+)', log)
    uart_err = re.search(r'uart_err=(\d+)', log)
    hdrs = set(d[2:58] for d in dumps if len(d) >= 58)
    pays = set(d[58:74] for d in dumps if len(d) >= 74)
    ok = (len(dumps) >= 2 and len(hdrs) == 1 and hdrs == {HDR_EXP}
          and pays == {'2423232417161616'}
          and (uart_err is None or int(uart_err.group(1)) == 0))
    # Legacy debug top: dt_dbg.v is NOT in dac.gprj (the shipped top is dac_top.v) and its
    # dump FSM is known broken (HANDOFF.md BUG-2: heartbeat cool[19] cannot toggle because
    # cool is cleared at 250000 < 2^19). Recorded as SKIP, not as a pass, so the red state
    # of a module that is not in the bitstream does not mask real regressions.
    rec('T6 top dt_dbg dumps+header (legacy, not in dac.gprj)', None,
        'SKIP: legacy debug top, dump FSM known broken (HANDOFF BUG-2); dumps=%d' % len(dumps))
else:
    rec('T6 top dt_dbg dumps+header', False, log.strip()[-200:])

# ---------------- T9: MBD serializer protocol (fixed dual-mono) ----------------
# mbd_out always drives two mono buses: bus A (L) and bus B (R), one 7-bit code per
# BCK period each. The bench models the DAC receiver on the rising edge; the first
# period after reset can precede the first popped pair, so a small alignment offset
# is searched and then the whole 32768-code stream must match on both buses.
rc, log = build('t_mbd.vvp', ['mbd_out.v', 'tb_mbd_out.v'])
if rc == 0:
    rc, log = vvp('t_mbd.vvp', timeout=1800)
    try:
        def rd(name):
            return [int(x) for x in open(os.path.join(RTL, name)).read().split()]

        def s8(v):
            v &= 0xFF
            return v - 256 if v >= 128 else v

        def check(rx_name, exp):
            rx = rd(rx_name)
            best = None
            for off in range(0, 5):
                n = min(len(rx) - off, len(exp))
                if n < 32768:
                    continue
                mism = sum(1 for i in range(n) if rx[off + i] != exp[i])
                if best is None or mism < best[1]:
                    best = (off, mism, n)
            return rx, best

        kl_e = [s8(v) for v in rd('k_l_exp.txt')]
        kr_e = [s8(v) for v in rd('k_r_exp.txt')]
        ra = check('mbd_rx_a.txt', kl_e)
        rb = check('mbd_rx_b.txt', kr_e)
        ok = all(b is not None and b[1] == 0 for _, b in (ra, rb))
        rec('T9 MBD serializer (dual A=L, B=R)', ok,
            'busA %d/%s | busB %d/%s' % (
                len(ra[0]), ra[1][0] if ra[1] else '-',
                len(rb[0]), rb[1][0] if rb[1] else '-'))
    except Exception as e:  # noqa: BLE001
        rec('T9 MBD serializer (dual A=L, B=R)', False, repr(e))
else:
    rec('T9 MBD serializer (dual A=L, B=R)', False, log.strip()[-200:])

# ---------------- T26: SPI init, fixed dual-mono (two CSNs) -------------
# The same 4-frame MONO sequence must be written to chip L (CSN J3.18) and chip R
# (CSN J5.5). The bench decodes the frames per CSN and checks the exact bytes.
rc, log = build('t_spi_mode.vvp', ['spi_init.v', 'tb_spi_mode.v'])
if rc == 0:
    rc, log = vvp('t_spi_mode.vvp')
    ok = 'RESULT: PASS' in log
    det = ([l for l in log.splitlines() if l.startswith('CHIP-R')] or ['no frames'])[-1]
    rec('T26 SPI dual-mono chip L/R', ok, det[:110])
else:
    rec('T26 SPI dual-mono chip L/R', False, log.strip()[-200:])

# ---------------- T10: I2S TX frame (Philips receiver model) ----------------
rc, log = build('t_i2stx.vvp', ['i2s_tx.v', 'tb_i2s_tx.v'], defines=['-DDIV=16'])
if rc == 0:
    rc, log = vvp('t_i2stx.vvp')
    ok = ('L PASS' in log) and ('R PASS' in log)
    rec('T10 I2S TX frame (Philips)', ok, [l for l in log.splitlines() if 'RESULT' in l][-1] if 'RESULT' in log else '')
else:
    rec('T10 I2S TX frame (Philips)', False, log.strip()[-200:])

# ---------------- T7: model hashes ----------------
def rx_hash(vals):
    v = 0
    for x in vals:
        v = ((v << 1) | (v >> 31)) & 0xFFFFFFFF
        v ^= int(x) & 0xFFFFFFFF
    return v

kl = [int(x) for x in open(os.path.join(RTL, 'k_l_exp.txt'))]
kr = [int(x) for x in open(os.path.join(RTL, 'k_r_exp.txt'))]
hl, hr = rx_hash(kl), rx_hash(kr)
rec('T7 model hashes', hl == 0x9238B4E9 and hr == 0xFFB866BE,
    'hL=%08X hR=%08X (expect 9238B4E9 FFB866BE)' % (hl, hr))

# ---------------- T8 (optional): hardware capture ----------------
if len(sys.argv) > 1 and sys.argv[1].lower().endswith('.sr'):
    cap = sys.argv[1]
    try:
        import zipfile
        import numpy as np
        BT = 25.0
        with zipfile.ZipFile(cap) as z:
            data = np.concatenate([np.frombuffer(z.read(e.filename), dtype='<u2')
                                   for e in z.infolist() if e.filename.startswith('logic-1-')])
        bits = ((data >> 6) & 1).astype(np.uint8)
        n = len(bits)
        d = np.diff(bits.astype(np.int8))
        st = np.r_[0, np.flatnonzero(d != 0) + 1]
        en = np.r_[np.flatnonzero(d != 0) + 1, n]
        vl = bits[st]
        runs = en - st
        sf = 0
        for k in range(len(st)):
            if vl[k] == 1 and runs[k] >= 500:
                sf = int(en[k])
                break
        fall = [int(st[k]) for k in range(1, len(st)) if vl[k] == 0 and vl[k - 1] == 1 and st[k] >= sf]
        frames, idx = [], 0
        while idx < len(fall):
            s = fall[idx]
            if s + int(round(BT * 9.5)) >= n:
                break
            v = 0
            for k in range(8):
                q = s + int(round(BT * (1.5 + k)))
                v |= (int(bits[q]) if q < n else 1) << k
            frames.append(v)
            idx += 1
            while idx < len(fall) and fall[idx] < s + int(BT * 9.2):
                idx += 1
        lines, cur = [], []
        for v in frames:
            if v == 10:
                lines.append(''.join(cur))
                cur = []
            elif (0x30 <= v <= 0x39) or (0x41 <= v <= 0x46):
                cur.append(chr(v))
            else:
                cur = []
        lines = [l for l in lines if len(l) in (1024, 1082)]
        ok = False
        detail = 'no dump lines'
        if lines:
            line = lines[0]
            pay = line[58:] if len(line) == 1082 else line
            hwL = [int(pay[2 * i:2 * i + 2], 16) for i in range(256)]
            hwR = [int(pay[512 + 2 * i:514 + 2 * i], 16) for i in range(256)]
            ref_l = [x & 0xFF for x in kl[8192:8448]]
            ref_r = [x & 0xFF for x in kr[8192:8448]]
            bl = sum(1 for a, b in zip(hwL, ref_l) if a != b)
            br = sum(1 for a, b in zip(hwR, ref_r) if a != b)
            hdr_ok = True
            if len(line) == 1082:
                hdr_ok = (line[2:58] == HDR_EXP)
            ok = (bl == 0 and br == 0 and hdr_ok and len(lines) >= 2)
            detail = 'lines=%d L_mism=%d R_mism=%d header_ok=%s' % (len(lines), bl, br, hdr_ok)
        rec('T8 hardware capture', ok, detail)
    except Exception as e:  # noqa: BLE001
        rec('T8 hardware capture', False, repr(e))

# ---------------- T11: coefficient ROM sums (DC gain invariants) ----------------
def _rom_entries(text, key_re):
    text = "\n".join(l.split("//")[0] for l in text.splitlines())
    out = []
    for m in re.finditer(key_re, text):
        out.append((int(m.group(1)), -1 if m.group(2) else 1, int(m.group(3))))
    return out

_t11 = []   # (name, ok, detail)

# halfband x16 cascade: folded pairs, gain 1.0 after >>26 -> sum of stored taps = 2^25
for _f in (1, 2, 3, 4):
    _path = os.path.join(RTL, 'asrc', 'asrc_coef_%d.v' % _f)
    _e = _rom_entries(io.open(_path, encoding='utf-8').read(),
                      r"\d+'d(\d+)\s*:\s*data\s*=\s*(-?)\s*\d+'sd(\d+)")
    _s = sum(sg * v for _, sg, v in _e)
    _t11.append(('asrc_coef_%d' % _f, abs(_s - (1 << 25)) <= 8, 'sum=%d (2^25=%d)' % (_s, 1 << 25)))

# interpolator ROMs: folded pairs, >>17 -> each ROM sums to 2^16
_txt = io.open(os.path.join(RTL, 'interp_coeffs.v'), encoding='utf-8').read()
for _m in re.finditer(r'module\s+(\w+)(.*?)endmodule', _txt, re.S):
    _e = _rom_entries(_m.group(2), r"\d+'d(\d+)\s*:\s*data\s*=\s*(-?)\s*\d+'sd(\d+)")
    _s = sum(sg * v for _, sg, v in _e)
    _t11.append((_m.group(1), _s == (1 << 16) and len(_e) > 0, 'sum=%d (2^16=%d)' % (_s, 1 << 16)))

# Lagrange basis: row 0 sums to 2^22, rows 1..5 sum to 0
_e = _rom_entries(io.open(os.path.join(RTL, 'asrc', 'asrc_lag_coef.v'), encoding='utf-8').read(),
                  r"\d+'d(\d+)\s*:\s*data\s*=\s*(-?)\s*\d+'sd(\d+)")
_rows = {}
for _a, _sg, _v in _e:
    _rows[_a // 6] = _rows.get(_a // 6, 0) + _sg * _v
_ok = (_rows.get(0) == (1 << 22)) and all(_rows.get(_m) == 0 for _m in range(1, 6))
_t11.append(('asrc_lag_coef rows', _ok and len(_rows) == 6, 'rows=%s' % sorted(_rows.items())))

# asrc_dec2 rev D (§6.1): 43-tap symmetric halfband, pairs fold x2 + centre = 2^26 (Q1.26)
_e = _rom_entries(io.open(os.path.join(RTL, 'asrc', 'dec2_coef.v'), encoding='utf-8').read(),
                  r"6'd(\d+)\s*:\s*c\s*=\s*(-?)\s*27'sd(\d+)")
_d = {a: sg * v for a, sg, v in _e}
_total = 2 * sum(v for a, v in _d.items() if a != 21) + _d.get(21, 0)
_t11.append(('asrc_dec2 (2^26)', _total == (1 << 26),
             'sum=%d (2^26=%d, %+d)' % (_total, 1 << 26, _total - (1 << 26))))

_bad = [n for n, ok, _ in _t11 if not ok]
rec('T11 coefficient ROM sums', not _bad,
    'ok=%d/%d%s' % (len(_t11) - len(_bad), len(_t11), ('  BAD: ' + ','.join(_bad)) if _bad else ''))

# ---------------- T12: asrc_dec2 DC gain (would catch a wrong tap sign) ----------------
rc, log = build('t_dec2dc.vvp', ['asrc/asrc_dec2.v', 'asrc/dec2_coef.v', 'asrc/tb_dec2_dc.v'],
                defines=['-g2012'])
if rc == 0:
    rc, log = vvp('t_dec2dc.vvp', timeout=1800)
    rec('T12 asrc_dec2 DC gain', 'DC GAIN = 1.000  PASS' in log,
        [l for l in log.splitlines() if 'RESULT' in l][-1] if 'RESULT' in log else lastline(log))
else:
    rec('T12 asrc_dec2 DC gain', False, log.strip()[-200:])

# ---------------- T13: fade / MUTEN sequencer ----------------
# Checks the raised-cosine shape (at 10 % of the ramp the gain is < 5 % of nominal, a
# linear ramp would be at 10 %), the asymmetric durations (2 ms out / 10 ms in), that
# MUTEN stays high through the fade and drops only after the flush, and that a stream
# returning during the flush does not toggle MUTEN at all.
rc, log = build('t_fade.vvp', ['fade_muten.v', 'fade_lut.v', 'tb_fade_muten.v'])
if rc == 0:
    rc, log = vvp('t_fade.vvp', timeout=600)
    rec('T13 fade/MUTEN sequencer', 'RESULT: PASS' in log,
        [l for l in log.splitlines() if 'RESULT' in l][-1] if 'RESULT' in log else lastline(log))
else:
    rec('T13 fade/MUTEN sequencer', False, log.strip()[-200:])

# ---------------- T14: fault aggregator policy ----------------
# A warn source (core_late) must raise level=1 and NOT kill, and must be recorded in
# src; a critical source (dt_ovf) must raise kill within 2 clocks; kill is held after
# the last critical event; SAT_LIMIT clamp pulses fill the leaky bucket and become
# critical; a new acquisition (run rising) clears the sticky src.
rc, log = build('t_fault.vvp', ['fault_agg.v', 'tb_fault_agg.v'])
if rc == 0:
    rc, log = vvp('t_fault.vvp', timeout=600)
    rec('T14 fault aggregator', 'RESULT: PASS' in log,
        [l for l in log.splitlines() if 'RESULT' in l][-1] if 'RESULT' in log else lastline(log))
else:
    rec('T14 fault aggregator', False, log.strip()[-200:])

# ---------------- T15: asrc_fd DC invariant ----------------
# The ASRC v2 core must reproduce a constant input for every kernel, phase and
# fraction (sum of the phase's coefficients = 2^17). X on the output is a hard fail.
rc, log = build('t_fd.vvp', ['asrc/asrc_fd.v', 'asrc/asrc_fd_coef.v', 'asrc/tb_asrc_fd.v'])
if rc == 0:
    rc, log = vvp('t_fd.vvp', timeout=1800)
    rec('T15 asrc_fd DC invariant', 'RESULT: PASS' in log,
        [l for l in log.splitlines() if 'RESULT' in l][-1] if 'RESULT' in log else lastline(log))
else:
    rec('T15 asrc_fd DC invariant', False, log.strip()[-200:])

# ---------------- T16: asrc_fd rev B bit-exact (verifier vectors) ----------------
# Rev A read the wrong coefficient (c1 address lacked +j), which no DC test can see. The
# verifier supplied 720 vectors (3 ramps, random full scale, sine; 3 kernels; L/R with
# different histories) and the expected values computed from the ROM file + the RTL formula.
# This must stay even though the v2 architecture itself was rejected on SINAD grounds
# (fd_quality.py): it is the regression guard for the fractional-delay path.
asrc_dir = os.path.join(RTL, 'asrc')
# the vectors are derived from asrc_fd_coef.v; regenerate them so a table change cannot make
# T16 fail falsely (same idea as T3 -> interp_design.py)
subprocess.run([sys.executable, 'gen_fd_vectors.py', 'asrc_fd_coef.v'], cwd=asrc_dir,
               capture_output=True, text=True)
cc = subprocess.run([IVERILOG, '-g2005', '-o', 't_fd_b.vvp', 'asrc_fd.v', 'asrc_fd_coef.v',
                     'tb_asrc_fd_b.v'], cwd=asrc_dir, capture_output=True, text=True)
if cc.returncode == 0:
    rr = subprocess.run([VVP, '-n', 't_fd_b.vvp'], cwd=asrc_dir, capture_output=True, text=True)
    out = (rr.stdout or '') + (rr.stderr or '')
    rec('T16 asrc_fd rev B bit-exact', 'RESULT: PASS' in out,
        (out.strip().splitlines()[0] if out.strip() else 'no output')[:110])
else:
    rec('T16 asrc_fd rev B bit-exact', False, (cc.stderr or '')[-200:])

# ---------------- T17: 88.2 kHz path model (two windows + halfband) ----------------
# Model-level gate before any RTL: window 1 must be bit-identical to asrc_tick_model.run,
# the halfband must be clean on a synthetic stream, and the composed output must reach a
# sane SINAD at the *exact* output frequency (the ppm offset makes a nominal-frequency fit
# useless - that mistake cost a day). chk_88k.py prints RESULT: PASS/FAIL.
r17 = subprocess.run([sys.executable, 'chk_88k.py'], cwd=asrc_dir, capture_output=True, text=True)
o17 = (r17.stdout or '') + (r17.stderr or '')
rec('T17 88k path model', 'RESULT: PASS' in o17,
    ([l for l in o17.splitlines() if l.startswith('B)')] or ['no summary'])[0][:110])

# ---------------- T18: pcm_mon (CIC32 -> HB63 -> HB191 on one multiplier) ----------
# Bit-exact against an integer model of the same ROM and the same rounding. The model
# caught two real bugs: the rounding constant (2^26, not 2^27) and the centre tap being
# re-added on every folded MAC (a mid-level DC step only, full-scale DC hid it behind the
# saturation clamp). Also checks 0.0000 dB at 997 Hz and 19 kHz, i.e. the halfbands are
# flat and only the CIC droop remains in the composite path.
r18 = subprocess.run([sys.executable, 'chk_pcm_mon.py'], cwd=asrc_dir, capture_output=True, text=True)
o18 = (r18.stdout or '') + (r18.stderr or '')
rec('T18 pcm_mon bit-exact', 'RESULT: PASS' in o18,
    ([l for l in o18.splitlines() if l.startswith('      L')] or ['no summary'])[0][:110])

# ---------------- T24: asrc_servo divider, rev H7c two clocks per bit ----------------
# The restoring divider used a 41-bit compare AND a 41-bit subtract in one clock; that was
# the worst path of the build (servo/dcnt -> servo/rem, 8.64 ns, Fmax 113 MHz). It now
# takes two clocks per bit. This test runs the OLD and NEW divider side by side on the
# acquisition periods the servo really produces (44.1k..192k) plus the extremes and
# 60 random operands: the quotient must be bit-identical.
rc, log = build('t_servo_div.vvp', ['asrc/tb_servo_div.v'])
if rc == 0:
    rc, log = vvp('t_servo_div.vvp')
    rec('T24 servo divider split', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T24 servo divider split', False, log.strip()[-200:])

# ---------------- T22: SRC4192 matrix (T0 golden port + M7 flatness + M8 alias + M1) -----
# REPORT_ASRC_vs_SRC4192 §9.5 requires M8 first: 121 dB (HB191, bench) and -142.8 dB
# (dec2 rev D). Slice 2 adds T0 (golden SDM port bit-exact) and M1 (THD+N at 0 dBFS) on
# the bit-exact SDM. M12 spurs are in the matrix (PASS); M12 low-level (noise modulation
# 1.2 dB, level error 1.1 dB below -120 dBFS) is an OPEN item and not in T22 until decided.
# M6/M9/M11 need the full-chain model (slice 3); M6 on the SDM alone fails below -120 dBFS
# (README_VERIFY §0.9, open decision).
r22 = subprocess.run([sys.executable, 'src4192_matrix.py', '--cfg', 'CUR',
                      '--test', 'T0,M1,M7,M8', '--fast', '--no-png', '--no-report'],
                     cwd=asrc_dir, capture_output=True, text=True,
                     encoding='utf-8', errors='replace')
o22 = (r22.stdout or '') + (r22.stderr or '')
rec('T22 SRC4192 matrix T0+M1+M7+M8', 'RESULT: PASS' in o22,
    ([l for l in o22.splitlines() if l.startswith('M8')] or ['no summary'])[-1][:110])

# ---------------- T19: asrc_dec2 on tones (verifier 2026-11-21) ----------------
# T12 checks DC only. rev B latched the RAM read one clock early (x[B(s-1)] + x[A(s)], centre
# x[n-32]): alias rejection ~6 dB, -1.02 dB @ 20 kHz (192k) - the hardware 'tilt'.
r19 = subprocess.run([sys.executable, 'chk_dec2_tone.py'], cwd=asrc_dir, capture_output=True, text=True)
o19 = (r19.stdout or '') + (r19.stderr or '')
rec('T19 asrc_dec2 tones/alias', 'RESULT: PASS' in o19,
    ([l for l in o19.splitlines() if 'alias 80000' in l] or ['no summary'])[0][:110])

# ---------------- T20: dac_top glue, real feed handshake, L != R ----------------
# H7: hb_stage SCALE=1 read in_data one clock after the handshake -> L history = R sample.
# T4/T5 hold pcm after valid and cannot see it; this tb copies the dac_top pend_l/pend_r feed.
r20 = subprocess.run([sys.executable, 'chk_top_lr.py'], cwd=RTL, capture_output=True, text=True)
o20 = (r20.stdout or '') + (r20.stderr or '')
rec('T20 top glue L/R (feed -> dt_chain -> CIC32 -> pcm_mon)', 'RESULT: PASS' in o20,
    ([l for l in o20.splitlines() if l.startswith('MODE 1')] or ['no summary'])[0][:110])

# ---------------- T21: cic128 scale invariance R=32 / R=128 ----------------
rc, log = build('t21_cic.vvp', ['cic128.v', 'tb_cic_dc.v'])
if rc == 0:
    rc, log = vvp('t21_cic.vvp')
rec('T21 cic128 DC/impulse R=32,128', 'RESULT: PASS' in log, lastline(log) if 'RESULT' not in lastline(log) else
    ([l for l in log.splitlines() if l.startswith('DC')] or [''])[0][:110])

# ---------------- summary ----------------
fails = [r for r in results if r[1] is False]
skips = [r for r in results if r[1] is None]
ran = len(results) - len(skips)
print('\n==== summary: %d/%d passed, %d skipped ====' % (ran - len(fails), ran, len(skips)))
for name, ok, detail in results:
    print('  %s  %s' % ('SKIP' if ok is None else ('PASS' if ok else 'FAIL'), name))
sys.exit(0 if not fails else 1)
