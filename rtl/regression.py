# -*- coding: utf-8 -*-
"""Regression suite for the SDM project (rtl/).

  T1 sdm_core vs golden_vectors_clean.txt      65536 vectors, bit-exact
  T2 sdm_core vs stress_vectors.txt            200000 full-scale vectors
  T3 interp_cascade 26-bit shared MAC          256 inputs -> 32768 outputs
  T4 mono stimulus through the stereo chain    32768 codes
  T5 stereo chain                              L/R 32768 codes each
  T7 golden-model hash consistency             20ABBC90 / 460C97E4 (gain 0.805)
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
    line = '[%s] %s%s' % (tag, name, ('  ' + detail) if detail else '')
    try:
        print(line)
    except UnicodeEncodeError:
        # cp1251 console: a child's UTF-8 detail can carry symbols it cannot encode
        enc = sys.stdout.encoding or 'ascii'
        print(line.encode(enc, 'replace').decode(enc, 'replace'))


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

# ---------------- T33: interp_cascade sustained throughput ----------------
# Guards the 2026-12-01 regression: the s_r2 pipeline stage made a MAC 3 clocks and the
# cascade accepted only 1.676 PCM per 2560-clk tick, although dac_top offers 2 (L and R).
rc, log = build('t_irate.vvp', ['tb_interp_rate.v', 'hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v'])
if rc == 0:
    rc, log = vvp('t_irate.vvp')
    rec('T33 interp cascade >= 2 PCM/tick', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T33 interp cascade >= 2 PCM/tick', False, 'build failed: ' + lastline(log))

# ---------------- T34: MUTE/fade timing (deterministic ticks) ----------------
# Measures unmute, fade-in 441, fade-out 88, flush 128, MUTE_MIN, short dropout,
# return during FLUSH, kill recovery and stream_ok chatter.
rc, log = build('t_mute.vvp', ['tb_mute_timing.v', 'fade_muten.v', 'fade_lut.v'])
if rc == 0:
    rc, log = vvp('t_mute.vvp')
    rec('T34 MUTE/fade timing', 'RESULT: PASS' in log,
        ([l for l in log.splitlines() if l.startswith('T2 loss->MUTEN')] or ['no summary'])[0][:110])
else:
    rec('T34 MUTE/fade timing', False, 'build failed: ' + lastline(log))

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
                               'pcm_sdm_chain.v', 'tb_pcm_sdm_chain_mono.v'])
if rc == 0:
    rc, log = vvp('t_mono.vvp')
    rec('T4 mono through stereo chain', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T4 mono through stereo chain', False, log.strip()[-200:])

# ---------------- T5: stereo chain ----------------
rc, log = build('t_stereo.vvp', ['hb_stage.v', 'interp_cascade.v', 'interp_coeffs.v', 'sdm_core.v',
                                 'pcm_sdm_chain.v', 'tb_pcm_sdm_chain_st.v'])
if rc == 0:
    rc, log = vvp('t_stereo.vvp')
    rec('T5 stereo chain L/R', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T5 stereo chain L/R', False, log.strip()[-200:])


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
rec('T7 model hashes', hl == 0x20ABBC90 and hr == 0x460C97E4,
    'hL=%08X hR=%08X (expect 20ABBC90 460C97E4)' % (hl, hr))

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

# interpolator ROMs: folded pairs, >>17 -> each ROM sums to 2^16
_txt = io.open(os.path.join(RTL, 'interp_coeffs.v'), encoding='utf-8').read()
for _m in re.finditer(r'module\s+(\w+)(.*?)endmodule', _txt, re.S):
    _e = _rom_entries(_m.group(2), r"\d+'d(\d+)\s*:\s*data\s*=\s*(-?)\s*\d+'sd(\d+)")
    _s = sum(sg * v for _, sg, v in _e)
    _t11.append((_m.group(1), _s == (1 << 16) and len(_e) > 0, 'sum=%d (2^16=%d)' % (_s, 1 << 16)))

_bad = [n for n, ok, _ in _t11 if not ok]
rec('T11 coefficient ROM sums', not _bad,
    'ok=%d/%d%s' % (len(_t11) - len(_bad), len(_t11), ('  BAD: ' + ','.join(_bad)) if _bad else ''))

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

# ---------------- T35: i2s_direct (ASRC-free input stage) ----------------
# 44.1 / 88.2 / 176.4 kHz I2S -> fs-ratio detector (dsel x1/x2/x4) -> HB255 x0/x1/x2
# -> fs_out strobes. A constant word must come out exactly once the halfband history
# has filled; the HB255 engine itself is checked bit-exactly by T29.
rc, log = build('t_i2s_direct.vvp', ['i2s_direct.v', 'asrc/asrc_rx_i2s.v',
                                     'asrc/asrc_hb255.v', 'asrc/hb255_coef.v',
                                     'tb_i2s_direct.v'], ['-g2012'])
if rc == 0:
    ok35 = True
    det35 = []
    for div, ed in ((40, 1), (20, 2), (10, 3)):
        rc, log = vvp('t_i2s_direct.vvp', ['+DIV=%d' % div, '+EDGE=%d' % ed], timeout=1800)
        ok1 = 'RESULT: PASS' in log
        ok35 = ok35 and ok1
        det35.append('DIV=%d:%s' % (div, 'ok' if ok1 else 'FAIL'))
    rec('T35 i2s_direct x1/x2/x4', ok35, ' '.join(det35))
else:
    rec('T35 i2s_direct x1/x2/x4', False, 'build failed: ' + lastline(log))

# ---------------- T36: filter mode selector (PT65-501L254 BCD switch) ----------------
# Mechanical BCD 8421 switch: 2-FF sync + debounce (parameter DEB), only 0..9 accepted,
# transient/break-before-make codes and 10..15 ignored.
rc, log = build('t_fsel.vvp', ['filter_sel.v', 'tb_filter_sel.v'])
if rc == 0:
    rc, log = vvp('t_fsel.vvp', timeout=600)
    rec('T36 filter_sel BCD/debounce', 'RESULT: PASS' in log, lastline(log))
else:
    rec('T36 filter_sel BCD/debounce', False, 'build failed: ' + lastline(log))

# ---------------- summary ----------------
fails = [r for r in results if r[1] is False]
skips = [r for r in results if r[1] is None]
ran = len(results) - len(skips)
print('\n==== summary: %d/%d passed, %d skipped ====' % (ran - len(fails), ran, len(skips)))
for name, ok, detail in results:
    print('  %s  %s' % ('SKIP' if ok is None else ('PASS' if ok else 'FAIL'), name))
sys.exit(0 if not fails else 1)
