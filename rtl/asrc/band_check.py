# -*- coding: utf-8 -*-
"""Amplitude response of the digital path (v1 cascade + Lagrange at 44.1 kHz), bit-exact.

Measures the gain at several tones by fitting a sine at the EXACT output frequency
f*(1+ppm) - the ppm offset makes a nominal-frequency fit useless.

Run from rtl/asrc:  python band_check.py [fs_in] [ppm]
"""
import os
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import asrc_tick_model as TM


def gain_at(fs_in, ppm, f0, n_ticks=2200):
    n_frames = int(n_ticks * TM.TICK / (112.896e6 / fs_in)) + 400
    F, L, R = TM.make_stimulus(fs_in, ppm, n_frames, f_l=f0, f_r=f0)
    sv = TM.Servo(LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6)
    out, tr = TM.run(F, L, R, 500, n_ticks, sv)
    y = [o[1] for o in out if o[1] is not None][-900:]
    y = np.asarray(y, dtype=float)
    fe = f0 * (1.0 + ppm * 1e-6)          # the servo pulls the tone by the ppm offset
    t = np.arange(len(y)) / 44100.0
    A = np.column_stack([np.sin(2 * np.pi * fe * t), np.cos(2 * np.pi * fe * t), np.ones_like(t)])
    c, *_ = np.linalg.lstsq(A, y, rcond=None)
    return float(np.hypot(c[0], c[1]))


if __name__ == '__main__':
    fs_in = float(sys.argv[1]) if len(sys.argv) > 1 else 48000.0
    ppm = float(sys.argv[2]) if len(sys.argv) > 2 else 100.0
    tones = (100.0, 1000.0, 5000.0, 10000.0, 15000.0, 18000.0, 20000.0)
    ref = None
    print('fs_in=%.0f ppm=%+.0f  digital path gain (1 kHz = 0 dB)' % (fs_in, ppm))
    for f in tones:
        g = gain_at(fs_in, ppm, f)
        if ref is None:
            ref = g
        print('  %6.0f Hz : %+7.3f dB' % (f, 20 * np.log10(g / ref)))
