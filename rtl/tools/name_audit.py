#!/usr/bin/env python3
"""name_audit — heuristic scanner for naming issues in the RTL (docs/NAMING.md).

Checks (heuristics; the result is a list for review, not a pass/fail gate):
  * clock nets whose name carries a number (clk25, clk_112m) - the net is 5 x MCLK,
    two families share it, so a numeric name is wrong or partial;
  * parameters/identifiers named MS, FS, dt_chain;
  * `_r` used for both "registered" and "right";
  * names with a wrong frequency (clk25 -> 112.896/122.88 MHz).
Usage: python rtl/tools/name_audit.py [rtl_dir]
"""
import os
import re
import sys

RULES = [
    (re.compile(r'\bclk\d+\w*'), 'numeric clock name: use clk_sys (role), not a frequency'),
    (re.compile(r'\bclk_\d+m\b'), 'frequency in clock name: one net runs at 112.896/122.88 MHz'),
    (re.compile(r'\bMS\b'), 'parameter MS: rename to MS_DIV / GRID_HALF'),
    (re.compile(r'\bFS_(CODE|OUT)\b'), 'FS_*: use FS_*_HZ (fs = sample rate, not full scale)'),
    (re.compile(r'\bdt_chain\b'), 'dt_chain: undocumented; pcm_sdm_chain or document'),
    (re.compile(r'\b(sclk|mosi)\b'), 'spi_init: use datasheet names cclk/cdti'),
    (re.compile(r'\b\w+_r\b'), '_r suffix: check registered vs right (use _q for registers)'),
]


def main():
    rtl = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    hits = 0
    for root, _, files in os.walk(rtl):
        if 'impl' in root.split(os.sep) or 'backup' in root or 'sim' in root.split(os.sep):
            continue
        for fn in files:
            if not fn.endswith(('.v', '.sdc')):
                continue
            path = os.path.join(root, fn)
            with open(path, encoding='utf-8', errors='replace') as f:
                for ln, line in enumerate(f, 1):
                    s = line.split('//')[0]
                    for rx, why in RULES:
                        for m in rx.finditer(s):
                            if why.startswith('_r suffix') and m.group(0) in ('bck_r', 'csn_r', 'mbd_r', 'rst_n'):
                                continue
                            hits += 1
                            print('%s:%d: %s -> %s' % (os.path.relpath(path, rtl), ln, m.group(0), why))
    print('RESULT: %d finding(s) (review list; not a gate)' % hits)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
