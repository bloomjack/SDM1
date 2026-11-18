# -*- coding: utf-8 -*-
"""Regression suite for the SDM project (rtl/).

  T1 sdm_core vs golden_vectors_clean.txt      65536 vectors, bit-exact
  T2 sdm_core vs stress_vectors.txt            200000 full-scale vectors
  T3 interp_cascade 26-bit shared MAC          256 inputs -> 32768 outputs
  T4 mono stimulus through the stereo chain    32768 codes
  T5 stereo chain                              L/R 32768 codes each
  T6 full top dt_dbg (rev D header + repeats)  UART dumps, counters and hashes
  T7 golden-model hash consistency             9238B4E9 / FFB866BE
  T8 hardware capture (optional argv[1])       decode .sr, classify the dump

Usage:  python regression.py [capture.sr]
Exit code 0 iff every check passes.
"""
import os
import re
import subprocess
import sys

RTL = os.path.dirname(os.path.abspath(__file__))
IVERILOG = r'C:\iverilog\bin\iverilog.exe'
VVP = r'C:\iverilog\bin\vvp.exe'
SIM = os.path.join(RTL, 'sim')

results = []


def rec(name, ok, detail=''):
    results.append((name, ok, detail))
    print('[%s] %s%s' % ('PASS' if ok else 'FAIL', name, ('  ' + detail) if detail else ''))


def sh(cmd, timeout=3600):
    p = subprocess.run(cmd, cwd=RTL, capture_output=True, text=True, timeout=timeout,
                       encoding='utf-8', errors='replace')
    return p.returncode, (p.stdout or '') + (p.stderr or '')


def build(out, files, defines=None):
    args = [IVERILOG, '-g2005', '-o', out] + (defines or []) + files
    return sh(args)


def vvp(out, plus=None, timeout=3600):
    args = [VVP, out] + (plus or [])
    return sh(args, timeout)


def lastline(log):
    ls = [l for l in log.strip().splitlines() if l.strip()]
    return ls[-1] if ls else ''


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
    rec('T6 top dt_dbg dumps+header', ok,
        'dumps=%d uart_err=%s header_ok=%s' % (len(dumps), uart_err.group(1) if uart_err else 'n/a',
                                               hdrs == {HDR_EXP}))
else:
    rec('T6 top dt_dbg dumps+header', False, log.strip()[-200:])

# ---------------- T9: MBD serializer protocol ----------------
rc, log = build('t_mbd.vvp', ['mbd_out.v', 'tb_mbd_out.v'])
if rc == 0:
    rc, log = vvp('t_mbd.vvp')
    try:
        rx_l = [int(x) for x in open(os.path.join(RTL, 'mbd_rx_l.txt')).read().split()]
        rx_r = [int(x) for x in open(os.path.join(RTL, 'mbd_rx_r.txt')).read().split()]
        kl_e = [int(x) for x in open(os.path.join(RTL, 'k_l_exp.txt'))]
        kr_e = [int(x) for x in open(os.path.join(RTL, 'k_r_exp.txt'))]
        n = min(len(rx_l), len(rx_r), len(kl_e), len(kr_e))
        bl = sum(1 for i in range(n) if rx_l[i] != (kl_e[i] & 0xFF) - (256 if (kl_e[i] & 0xFF) >= 128 else 0))
        br = sum(1 for i in range(n) if rx_r[i] != (kr_e[i] & 0xFF) - (256 if (kr_e[i] & 0xFF) >= 128 else 0))
        ok = (n >= 32768 and bl == 0 and br == 0)
        rec('T9 MBD DDR serializer', ok, 'n=%d L_mism=%d R_mism=%d' % (n, bl, br))
    except Exception as e:  # noqa: BLE001
        rec('T9 MBD DDR serializer', False, repr(e))
else:
    rec('T9 MBD DDR serializer', False, log.strip()[-200:])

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

# ---------------- summary ----------------
fails = [r for r in results if not r[1]]
print('\n==== summary: %d/%d passed ====' % (len(results) - len(fails), len(results)))
for name, ok, detail in results:
    print('  %s  %s' % ('PASS' if ok else 'FAIL', name))
sys.exit(0 if not fails else 1)
