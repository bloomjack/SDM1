# thdaudiometer

Digital audio path measurements from SLogic16U3 / sigrok `.sr` captures.
Stimulus comes from `../siggen/siggen.py`; analysis is fully offline and deterministic.

Verified 2026-11-21: `selftest` PASS (14/14), revH7 monitor gains reproduced to
+-0.01 dB against `VERIFY_REVH7.md`, echo DC/ramp bit-exact.

## Why

A logic analyzer capture of I2S is the only way to see the exact digital words before the
DAC. Recording that stream to a file and computing every metric from the file makes a
measurement reproducible, re-analyzable and attributable to a build. The tool never
measures the analog output; it measures the digital chain (ASRC, CIC, halfbands, i2s_tx,
rounding).

## Quick start

```powershell
python thd.py selftest
python thd.py doctor
python thd.py analyze cap.sr --map revh7_monitor --freq 10000
python thd.py suite presets\revh7_monitor_offline.json --out runs\revh7
```

## Layout

```
thd.py                      entry point
thdaudiometer/
  cli.py                    argparse commands and exit codes
  srzip.py                  .sr reader (metadata, unitsize, packed samples)
  decode.py                 I2S/LJ decoder, mid-phase strobe + vote, marker, maps
  metrics.py                level, ML frequency, H2..HN, THD/THD+N/SNR/SINAD, spurs
  response.py               -3 dB, dB/oct slope, ripple
  limits.py                 PASS/FAIL/WARN/SKIP/INVALID, limit keys
  stim.py                   source loading, transparency, sweep seq builder
  capture.py                sigrok-cli adapter, rate/budget checks, doctor
  suite.py                  suite engine, live bench orchestration
  report.py                 results.json/csv/md, console list, compare
  selftest.py               synthetic I2S writer and offline checks
maps/                       channel maps (per bitstream!)
presets/                    suites (offline and live)
```

## Design rules

- **File is the unit of truth.** Capture writes `.sr` + `.capture.json`; analysis reads
  the file. A failed row keeps its evidence path.
- **fs from LRCK, slot from BCK edges, word size from the map.** No constants from old
  scripts.
- **Mid-phase DIN strobe with a 3-point vote.** `bit_disagreements` is reported; it must
  be 0.
- **ML frequency.** Gaussian-windowed periodogram peak, then LS fit. An FFT-bin peak is
  not accurate enough for 0.05 dB gain work.
- **Honest SKIP.** `not_observable` (-3 dB beyond Nyquist, aliased harmonics, 20 kHz THD
  at 44.1 kHz) is a result with a reason, not a number.
- **One item = one row = one evidence file.** The suite list is the primary interface.

## Commands

| Command | Purpose |
|---|---|
| `doctor [--scan]` | launcher, sigrok, siggen, numpy, optional device scan |
| `selftest` | synthetic srzip -> decode -> metrics -> suite, no hardware |
| `analyze CAP --map M [--freq F] [--stim SRC]` | one capture, full metric vector |
| `suite SUITE [--out DIR] [--baseline DIR] [--only IDs] [--dry-run]` | run a list, write results |
| `matrix --fs .. --freqs .. --map M --out suite.json` | generate an fs x frequency suite |
| `seq --freqs .. --fs .. --out seq.json` | marker/guard/tone sweep for siggen |
| `capture --out cap.sr --map M --fs 48000` | bounded LA capture of a running stream |
| `compare A B` | delta table between two results.json |

Exit codes: 0 ok, 2 usage, 3 device, 4 capture, 5 FAIL, 6 decode/format, 7 no data.

## Suite item types

`level`, `response`, `distortion`, `noise`, `channels`, `transparency`, `health`,
`cutoff`. See `.kilo/skills/thdaudiometer/SKILL.md` and
`references/measurement-definitions.md` for keys and semantics.

## Dependencies on siggen

Stable CLI used today: `play --in/--script --loop --duration --json`, `seq` schema v1
(`marker/silence/dc/ramp/step/tone/multitone/arbitrary/repeat`). The live workflow builds
a `marker -> silence(10 ms) -> tone(60-70 ms) -> silence(5 ms)` seq and captures after a
700 ms settle. Pending siggen work (ready-file, segment offsets, loop gap, per-item
underrun timestamps) will replace the settle delay and the "end seq on silence" rule.

## Limits

- Digital domain only; analog DAC measurements need a different instrument.
- 44.1 kHz monitor: -3 dB is beyond Nyquist, THD at 20 kHz is not observable.
- 16-channel capture budget is 2^21 samples (42 ms at 50 MHz, 84 ms at 25 MHz).
- Channel maps change with the bitstream; re-verify with a DC capture (exact code) and a
  ramp (exact step), and check the absolute level.
