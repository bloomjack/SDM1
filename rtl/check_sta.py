#!/usr/bin/env python3
"""STA gate for the dual-family build (dac_direct).

Parses impl/pnr/sdm_dbg.tr produced by Gowin PnR and checks:
  * Fmax >= REQ_MHZ, where REQ_MHZ comes from the *effective* period including the PLL
    jitter modelled by `set_clock_uncertainty 0.150` in dac_direct.sdc:
    period 8.138 ns (worst case 122.88 MHz, 48 family), effective 7.988 ns -> 125.188 MHz
    (44.1 family runs the same net at 112.896 MHz, 8.858 ns -> more margin)
  * setup/hold TNS == 0 and no violating endpoints
  * margin >= WARN_MARGIN_PCT (default 5 %) is reported as a warning only

Usage:  python check_sta.py [path\to\sdm_dbg.tr]
Exit code 0 = gate passed, 1 = gate failed (usable in CI / release checklist).
"""
import os
import re
import sys

PERIOD_NS = 8.138
UNCERTAINTY_NS = 0.150          # must match dac_direct.sdc
REQ_MHZ = 1000.0 / (PERIOD_NS - UNCERTAINTY_NS)
WARN_MARGIN_PCT = 5.0


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        here, 'impl', 'pnr', 'sdm_dbg.tr')
    if not os.path.exists(path):
        print('FAIL: report not found: %s' % path)
        return 1

    text = open(path, encoding='utf-8', errors='replace').read()
    lines = text.splitlines()

    fmax = None
    for i, line in enumerate(lines):
        if fmax is None and 'Max Frequency Summary' in line:
            for row in lines[i:i + 12]:
                m = re.match(r'\s*\d+\s+clk_sys\s+([\d.]+)\(MHz\)\s+([\d.]+)\(MHz\)', row)
                if m:
                    fmax = float(m.group(2))
                    break

    tns = {}
    for i, line in enumerate(lines):
        if not tns and 'Total Negative Slack Summary' in line:
            for row in lines[i:i + 12]:
                m = re.match(r'\s*(clk_sys|sys_clk)\s+(setup|hold)\s+(-?[\d.]+)\s+(\d+)', row)
                if m:
                    tns[(m.group(1), m.group(2))] = (float(m.group(3)), int(m.group(4)))

    if fmax is None:
        print('FAIL: Fmax row not found in %s' % path)
        return 1
    if not tns:
        print('FAIL: TNS summary not found in %s' % path)
        return 1

    ok = True
    margin = (fmax - REQ_MHZ) / REQ_MHZ * 100.0
    print('Fmax  : %.3f MHz (required %.3f MHz, margin %+.2f %%)' % (fmax, REQ_MHZ, margin))
    if fmax < REQ_MHZ:
        ok = False

    for (clk, kind), (value, endpoints) in sorted(tns.items()):
        print('TNS   : %-7s %-5s %8.3f  endpoints=%d' % (clk, kind, value, endpoints))
        if value < 0 or endpoints > 0:
            ok = False

    if ok and margin < WARN_MARGIN_PCT:
        print('WARN  : margin below %.1f %%; next RTL edit may close it - re-check STA' %
              WARN_MARGIN_PCT)

    print('GATE  : %s' % ('PASS' if ok else 'FAIL'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
