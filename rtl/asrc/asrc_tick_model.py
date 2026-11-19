"""ASRC tick-mode + servo reference model (verifier, 2026-11-19).  Bit-exact spec of
asrc_servo.v + asrc_core_t.v.  Generates the golden for tb_asrc_tick.v.

Time base: clk cycles c = 0,1,2,...  (tcnt == c).  Events:
  frame at cycle F_k  (k = 0,1,...): input pair (L_k, R_k) enters the cascade; servo k <- k+1,
                      ts_last <- F_k  (visible to ticks at cycles > F_k)
  tick  at cycle T_i = T0 + i*2560 (fs_out = 112.896 MHz / 2560 = 44.1 kHz)

Servo (all phase quantities mod 2^56, 16 integer + 40 fractional bits, unit = dense sample):
  ACQ    : count frames; ts_first = time of the 1st frame counted, PN = F(N-th after) - ts_first,
           N = 2^ACQ_LOG2 (default 1024 -> period error <= 0.4 ppm)
           DPC = floor((16*2^40*N + PN/2) / PN)   dense samples per clk, Q40 (= 16/P_est)
           R0  = DPC * 2560                        dense samples per tick, Q40
           ready on the next frame (frame N+1 of the acquisition)
  PRESET : first tick with T > F_ready:  phi <- W_est - 52<<40, I <- 0
  RUN    : every tick:
           dt    = min(T - ts_last, 65535)
           W_est = ((16*k_last) mod 2^16) << 40  +  dt*DPC                       (mod 2^56)
           e     = s56(W_est - (4+S_T)<<40 - phi)                                 (S_T = 48)
           I    += e;  R = R0 + (e >> KP) + (I >> KI)            (>> = arithmetic)
           output window: n = phi >> 40 (16 bit), mu = (phi >> 16) & 0xFFFFFF
           phi  = (phi + R) mod 2^56
           lock: |e| < 2^38 for LOCK_N consecutive ticks; gear after GEAR_N ticks:
                 I <- (I >> KI1) << KI2, (KP, KI) <- (KP2, KI2)
  The preset tick itself uses e = 0 (R = R0) and produces the first window.
Core: the output of tick i (window at n_i, mu_i, both channels) is presented at tick i+1.
"""
import os
import sys
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import asrc_model as M  # noqa: E402  (rev B model: hb_cascade, lagrange)

MOD = 1 << 56
TICK = 2560


def s56(x):
    x &= MOD - 1
    return x - MOD if x >> 55 else x


class Servo:
    def __init__(self, KP1=12, KI1=26, KP2=15, KI2=32, LOCK_N=4410, GEAR_N=88200, S_T=48, ACQ_LOG2=10):
        self.KP, self.KI, self.KP2, self.KI2 = KP1, KI1, KP2, KI2
        self.KI1 = KI1
        self.LOCK_N, self.GEAR_N, self.S_T = LOCK_N, GEAR_N, S_T
        self.ACQ_N = 1 << ACQ_LOG2; self.ACQ_LOG2 = ACQ_LOG2
        self.k = -1; self.ts = 0; self.acq = 0; self.ts_first = 0
        self.ready_at = None; self.state = 'ACQ'
        self.DPC = 0; self.R0 = 0; self.R = 0; self.I = 0; self.phi = 0
        self.lockcnt = 0; self.locked = False; self.nrun = 0; self.geared = False
        self.phi_abs = 0   # model-only: unwrapped phase, same arithmetic

    def frame(self, F):
        self.k += 1; self.ts = F
        if self.state == 'ACQ':
            if self.acq == 0:
                self.ts_first = F
            elif self.acq == self.ACQ_N:
                PN = F - self.ts_first                       # sum of ACQ_N periods
                num = 1 << (44 + self.ACQ_LOG2)              # 16 * 2^40 * ACQ_N
                self.DPC = (num + PN // 2) // PN
                self.R0 = self.DPC * TICK
            elif self.acq == self.ACQ_N + 1:
                self.state = 'PRESET'
            self.acq += 1

    def tick(self, T):
        """returns (n, mu) for this tick or None (no window)"""
        if self.state == 'ACQ':
            return None
        dt = min(T - self.ts, 65535)
        west = ((((16 * self.k) & 0xFFFF) << 40) + dt * self.DPC) % MOD
        if self.state == 'PRESET':
            self.phi = (west - ((4 + self.S_T) << 40)) % MOD
            self.phi_abs = (16 * self.k << 40) + dt * self.DPC - ((4 + self.S_T) << 40)
            self.I = 0; self.R = self.R0; e = 0
            self.state = 'RUN'
        else:
            e = s56(west - ((4 + self.S_T) << 40) - self.phi)
            self.I += e
            self.R = self.R0 + (e >> self.KP) + (self.I >> self.KI)
        self.e = e
        n = (self.phi >> 40) & 0xFFFF
        mu = (self.phi >> 16) & 0xFFFFFF
        self.n_abs = self.phi_abs >> 40
        assert (self.n_abs & 0xFFFF) == n and ((self.phi_abs >> 16) & 0xFFFFFF) == mu
        self.phi = (self.phi + self.R) % MOD
        self.phi_abs += self.R
        self.lockcnt = self.lockcnt + 1 if abs(e) < (1 << 38) else 0
        if self.lockcnt >= self.LOCK_N:
            self.locked = True
        self.nrun += 1
        if not self.geared and self.nrun >= self.GEAR_N:
            self.I = (self.I >> self.KI1) << self.KI2
            self.KP, self.KI = self.KP2, self.KI2
            self.geared = True
        return n, mu


def make_stimulus(fs_in, ppm, n_frames, f_l=997.0, f_r=7000.0, amp=0.5, F0=1000, seed=1):
    P = 112.896e6 / (fs_in * (1 + ppm * 1e-6))
    F = [F0 + int(round(k * P)) for k in range(n_frames)]
    k = np.arange(n_frames)
    L = np.round(amp * ((1 << 25) - 1) * np.sin(2 * np.pi * f_l * k / fs_in)).astype(np.int64)
    R = np.round(amp * ((1 << 25) - 1) * np.sin(2 * np.pi * f_r * k / fs_in + 0.3)).astype(np.int64)
    return F, [int(v) for v in L], [int(v) for v in R]


def run(F, L, R, T0, n_ticks, servo):
    coefs = [M.load_coef(os.path.join(HERE, 'asrc_coef_%d.v' % s)) for s in (1, 2, 3, 4)]
    dL = M.hb_cascade(L, coefs); dR = M.hb_cascade(R, coefs)
    fq = M.lagrange_fixed()
    out = []           # (tick index, yl, yr) presented at that tick
    trace = []         # (tick, n, mu, e, R)
    pend = None
    fi = 0
    for i in range(n_ticks):
        T = T0 + i * TICK
        while fi < len(F) and F[fi] < T:           # frames strictly before the tick cycle
            servo.frame(F[fi]); fi += 1
        if pend is not None:
            out.append((i,) + pend)
            pend = None
        w = servo.tick(T)
        if w is not None:
            n, mu = w
            na = servo.n_abs
            if na - 2 < 0 or na + 3 >= len(dL):
                yl = yr = None
            else:
                yl = M.lagrange(dL[na - 2:na + 4], mu, fq)
                yr = M.lagrange(dR[na - 2:na + 4], mu, fq)
            pend = (yl, yr)
            trace.append((i, n, mu, servo.e, servo.R, int(servo.locked)))
    return out, trace


def write_golden(d, fs_in=48000.0, ppm=100.0, n_ticks=3000, LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6):
    os.makedirs(d, exist_ok=True)
    n_frames = int(n_ticks * TICK / (112.896e6 / fs_in)) + 200
    F, L, R = make_stimulus(fs_in, ppm, n_frames)
    T0 = 500
    sv = Servo(LOCK_N=LOCK_N, GEAR_N=GEAR_N, ACQ_LOG2=ACQ_LOG2)
    out, tr = run(F, L, R, T0, n_ticks, sv)
    with open(os.path.join(d, 'tick_frames.txt'), 'w') as f:
        for a, b, c in zip(F, L, R):
            f.write('%d %d %d\n' % (a, b, c))
    with open(os.path.join(d, 'tick_out.txt'), 'w') as f:
        f.write('# tick yl yr  (T0=%d, TICK=%d, fs_in=%.1f, ppm=%+.1f, LOCK_N=%d, GEAR_N=%d, ACQ_LOG2=%d)\n'
                % (T0, TICK, fs_in, ppm, LOCK_N, GEAR_N, ACQ_LOG2))
        for (i, yl, yr) in out:
            if yl is not None:
                f.write('%d %d %d\n' % (i, yl, yr))
    with open(os.path.join(d, 'tick_trace.txt'), 'w') as f:
        f.write('# tick n mu e R locked\n')
        for t in tr:
            f.write('%d %d %d %d %d %d\n' % t)
    return F, L, R, out, tr, sv


if __name__ == '__main__':
    # usage: python3 asrc_tick_model.py [dir] [fs_in] [ppm] [n_ticks]
    #   (tb_asrc_tick.v uses LOCK_N=400, GEAR_N=1500, ACQ_LOG2=6 - keep them in sync)
    a = sys.argv[1:]
    d = a[0] if len(a) > 0 else 'golden_tick'
    fs = float(a[1]) if len(a) > 1 else 48000.0
    ppm = float(a[2]) if len(a) > 2 else 100.0
    nt = int(a[3]) if len(a) > 3 else 5200
    F, L, R, out, tr, sv = write_golden(d, fs_in=fs, ppm=ppm, n_ticks=nt)
    first = tr[0][0]
    lk = next((t[0] for t in tr if t[5]), None)
    print('fs_in %.1f %+.1f ppm: frames %d, outputs %d, preset at tick %d, locked at tick %d, DPC=%d, R0=%d'
          % (fs, ppm, len(F), sum(1 for o in out if o[1] is not None), first, lk if lk is not None else -1, sv.DPC, sv.R0))
    ee = np.array([t[3] for t in tr[50:]]) / 2.0 ** 40
    print('e after preset+50: max |e| = %.4f dense' % np.abs(ee).max())
