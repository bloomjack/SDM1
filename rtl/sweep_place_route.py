# -*- coding: utf-8 -*-
"""Place/Route sweep for dac.gprj - run after EVERY RTL change.

The netlist is at 28/28 DSP and ~90 % occupancy on the last interpolator stage, so a
one-character RTL edit can move the whole placement. Measured on this project:

    same netlist, Place=2:  Route 0 -> 112.9 MHz, Route 1 -> 115.6, Route 2/3 -> 118.9
    Place 0 and 1:          95...97 MHz (do not pass)

So the variant list is ordered by the values that historically won, and the winner is
kept only if check_sta.py reports GATE PASS (Fmax >= 112.892 MHz, TNS 0 for every clock).

Usage:
    python sweep_place_route.py                 # default variant list
    python sweep_place_route.py 2:2 2:1 3:2     # explicit Place:Route list
    python sweep_place_route.py --dry-run       # print the variant list only

The script writes impl/project_process_config.json for each variant, runs
`gw_sh` (open_project + run all), and finally re-applies the winning variant and
rebuilds it, so impl/ always matches the saved config. Exit code 0 iff a winner exists.
It never flashes; programming is a separate, explicit step.
"""
import json
import os
import re
import subprocess
import sys

RTL = os.path.dirname(os.path.abspath(__file__))
CFG = os.path.join(RTL, 'impl', 'project_process_config.json')
FS = os.path.join(RTL, 'impl', 'pnr', 'sdm_dbg.fs')
GW_SH = r'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe'

DEFAULT = [('2', '1'), ('2', '2'), ('2', '0'), ('3', '2'), ('3', '1'), ('1', '2')]


def set_options(place, route):
    with open(CFG, 'r', encoding='utf-8') as f:
        cfg = json.load(f)
    cfg['Place_Option'] = place
    cfg['Route_Option'] = route
    with open(CFG, 'w', encoding='utf-8') as f:
        json.dump(cfg, f, indent=1)


def run_flow():
    p = subprocess.run([GW_SH], cwd=RTL,
                       input='open_project dac.gprj\nrun all\nexit\n',
                       capture_output=True, text=True)
    log = (p.stdout or '') + (p.stderr or '')
    if 'ERROR' in log or 'remains a black box' in log:
        bad = [l.strip() for l in log.splitlines() if 'ERROR' in l or 'black box' in l]
        raise SystemExit('SYNTHESIS/PnR ERROR - the flow did not complete:\n  '
                         + '\n  '.join(bad[:8]))


def gate():
    p = subprocess.run([sys.executable, 'check_sta.py'], cwd=RTL,
                       capture_output=True, text=True)
    out = (p.stdout or '') + (p.stderr or '')
    m = re.search(r'Fmax\s*:\s*([\d.]+)', out)
    mg = re.search(r'margin\s*([+-][\d.]+)\s*%', out)
    tns_ok = True
    for mm in re.finditer(r'TNS\s*:\s*(\S+)\s+(setup|hold)\s+(-?[\d.]+)', out):
        if abs(float(mm.group(3))) > 1e-9:
            tns_ok = False
    ok = ('GATE  : PASS' in out) and tns_ok
    return (float(m.group(1)) if m else 0.0,
            float(mg.group(1)) if mg else -99.0,
            ok)


def try_variant(place, route):
    # a stale .fs/.tr is the trap this sweep exists to avoid: a silent synthesis failure
    # leaves the previous build in place and every variant then "passes" with the same Fmax
    before = os.path.getmtime(FS) if os.path.exists(FS) else 0.0
    set_options(place, route)
    run_flow()
    if not os.path.exists(FS) or os.path.getmtime(FS) <= before:
        raise SystemExit('the bitstream was not regenerated (stale impl/) - build failed')
    fmax, margin, ok = gate()
    size = os.path.getsize(FS) if os.path.exists(FS) else 0
    print('Place=%s Route=%s  Fmax=%.3f MHz  margin=%+.2f%%  gate=%s  fs=%d B'
          % (place, route, fmax, margin, 'PASS' if ok else 'FAIL', size), flush=True)
    return fmax, margin, ok


def main(argv):
    if '--dry-run' in argv:
        for p, r in DEFAULT:
            print('%s:%s' % (p, r))
        return 0
    variants = [(a.split(':')[0], a.split(':')[1]) for a in argv if ':' in a] or DEFAULT
    results = [(try_variant(p, r), p, r) for p, r in variants]
    good = [x for x in results if x[0][2]]
    if not good:
        print('NO VARIANT PASSES THE GATE - the RTL itself must be fixed')
        return 1
    best = max(good, key=lambda x: x[0][0])
    print('WINNER Place=%s Route=%s Fmax=%.3f MHz margin=%+.2f%%'
          % (best[1], best[2], best[0][0], best[0][1]))
    print('rebuilding the winner so impl/ matches the saved config ...', flush=True)
    try_variant(best[1], best[2])
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
