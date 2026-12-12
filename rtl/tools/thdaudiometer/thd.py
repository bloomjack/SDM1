#!/usr/bin/env python
"""thdaudiometer entry point.

Usage examples:
  python thd.py selftest
  python thd.py doctor --scan
  python thd.py analyze cap.sr --map revh7_monitor --freq 10000
  python thd.py suite presets/revh7_monitor_offline.json --out runs/revh7
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

from thdaudiometer.cli import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
