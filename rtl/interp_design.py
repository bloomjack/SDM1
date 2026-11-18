# ============================================================================
#  interp_cascade x128 — phase 3a: coefficients + fixed-point reference
#
#  7 halfband stages (Kaiser window, ~140 dB), passband 20 kHz, tap counts from
#  SPEC §5: 199/35/27/23/23/23/23.
#  Prototype halfband: centre 0.5, even offsets 0, odd offsets sum to 0.5.
#  Interpolation is the standard polyphase form (one phase = passthrough):
#      y[2m]   = sum_{j=0..L-1} c[j] * x[m-j]       c = 2*h_odd, Q1.17, sum(c) = 1
#      y[2m+1] = x[m - (L/2 - 1)]                    passthrough with delay
#  Fixed point: samples Q1.27 (signed 28 bit); even phase rounded (p + 2^16) >> 17,
#  saturated to 28 bit; requantization to 28 bit after every stage (SPEC §5).
# ============================================================================
import numpy as np
from scipy import signal

FS = 44100.0
OSR = 128
FPASS = 20000.0
TAPS = [199, 35, 27, 23, 23, 23, 23]
FC = 17
FSMP = 25
KMAX = (1 << FSMP) - 1
TARGET_SUM = 1 << FC


def halfband(n):
    half = (n - 1) // 2
    k = np.arange(n) - half
    h = 0.5 * np.sinc(0.5 * k) * np.kaiser(n, 14.46)
    h[half] = 0.5
    h[np.abs(k) % 2 == 0] = 0.0
    h[half] = 0.5
    odd = np.abs(k) % 2 == 1
    h[odd] *= 0.5 / h[odd].sum()
    return h


coeffs, protos = [], []
print('stage  N  taps c[]  sum(c)  max|c|')
for i, n in enumerate(TAPS):
    h = halfband(n)
    odd = h[np.abs(np.arange(n) - (n - 1) // 2) % 2 == 1]
    c = np.round(2.0 * odd * (1 << FC)).astype(np.int64)
    d = TARGET_SUM - int(c.sum())
    assert d % 2 == 0, d
    j = int(np.argmax(np.abs(c)))
    c[j] += d // 2
    c[len(c) - 1 - j] += d // 2
    assert int(c.sum()) == TARGET_SUM and np.array_equal(c, c[::-1])
    coeffs.append(c)
    protos.append(h)
    print('%5d %3d %8d %7d %7.4f' % (i, n, len(c), int(c.sum()), np.max(np.abs(c)) / (1 << FC)))


def stage_h(c, f_hz, fs_out):
    cc = c.astype(float) / (1 << FC)
    w = 2 * np.pi * f_hz / fs_out
    return np.abs(np.polyval(cc[::-1], np.exp(-1j * w)))


print('\nimage rejection per stage (worst over 0..20 kHz image band):')
for i, c in enumerate(coeffs):
    fs_in = FS * 2 ** i
    fs_out = 2 * fs_in
    # prototype response at the output rate (same shape as the doubled filter)
    h = protos[i]
    k = np.arange(len(h))
    f_img = fs_in - np.linspace(0.0, FPASS, 2001)
    H = np.abs(np.exp(-2j * np.pi * np.outer(f_img, k) / fs_out) @ h)
    print('  stage %d: %6.1f dB' % (i, 20 * np.log10(H.max() / h.sum())))


def cascade_fixed(xin):
    acc = np.asarray(xin, dtype=np.int64)
    out_stages = []
    for c in coeffs:
        L = len(acc)
        Lc = len(c)
        xp = np.r_[np.zeros(Lc, dtype=np.int64), acc]
        even = np.zeros(L, dtype=np.int64)
        for j, cc in enumerate(c):
            if cc:
                even += cc * xp[Lc + np.arange(L) - j]
        even = (even + (1 << (FC - 1))) >> FC
        even = np.clip(even, -KMAX - 1, KMAX)
        odd = xp[Lc + np.arange(L) - (Lc // 2 - 1)]
        out = np.empty(2 * L, dtype=np.int64)
        out[0::2] = even
        out[1::2] = odd
        acc = out
        out_stages.append(acc.copy())
    return out_stages


def cascade_float(x):
    y = np.asarray(x, dtype=float)
    for c in coeffs:
        cc = c.astype(float) / (1 << FC)
        L = len(y)
        even = np.convolve(y, cc, mode='full')[:L]
        odd = np.r_[np.zeros(len(c) // 2 - 1), y][:L]
        out = np.empty(2 * L)
        out[0::2] = even
        out[1::2] = odd
        y = out
    return y


NIN = 1 << 12
n = np.arange(NIN)
AMP = 10 ** (-3 / 20)
x = AMP * np.sin(2 * np.pi * 1000.0 * n / FS + 0.2)
xi = np.round(x * (1 << FSMP)).astype(np.int64)
stf = cascade_fixed(xi)
yf = stf[-1].astype(float) / (1 << FSMP)
yr = cascade_float(x)
print('\nfixed cascade: %d in -> %d out; peak fixed %.3f dBFS, float %.3f dBFS'
      % (NIN, len(yf), 20 * np.log10(np.max(np.abs(yf))), 20 * np.log10(np.max(np.abs(yr)))))
w = signal.windows.blackmanharris(len(yf))
E = np.fft.rfft((yf - yr) * w)
S = np.fft.rfft(yr * w)
f = np.fft.rfftfreq(len(yf), 1 / (FS * OSR))
band = f <= FPASS
print('  in-band fixed-vs-float error: %.1f dB below signal'
      % (20 * np.log10(np.sqrt(np.sum(np.abs(S[band]) ** 2)) /
                       np.sqrt(np.sum(np.abs(E[band]) ** 2)))))

NG = 256
xg = np.round(AMP * np.sin(2 * np.pi * 997.0 * np.arange(NG) / FS + 0.1) * (1 << FSMP)).astype(np.int64)
stg = cascade_fixed(xg)
with open('interp_golden.txt', 'w', encoding='ascii', newline='\n') as fp:
    for s in range(7):
        fp.write('# stage %d\n' % s)
        for v in stg[s]:
            fp.write('%d\n' % int(v))
print('wrote interp_golden.txt (%d values, 7 stages)' % sum(len(s) for s in stg))

# input/output vectors for the RTL testbench
with open('interp_in.txt', 'w', encoding='ascii', newline='\n') as fp:
    for v in xg:
        fp.write('%d\n' % int(v))
with open('interp_out.txt', 'w', encoding='ascii', newline='\n') as fp:
    for v in stg[6]:
        fp.write('%d\n' % int(v))
print('wrote interp_in.txt (%d) and interp_out.txt (%d)' % (len(xg), len(stg[6])))

with open('interp_coeffs.v', 'w', encoding='ascii', newline='\n') as fp:
    fp.write('// generated by interp_design.py - halfband odd-phase coefficients, Q1.17\n')
    fp.write('// each ROM holds the first L/2 coefficients (folded symmetric FIR)\n')
    for s, c in enumerate(coeffs):
        half = len(c) // 2
        aw = int(np.ceil(np.log2(half)))
        fp.write('// stage %d: L=%d taps (symmetric), folded %d MACs, sum = %d\n'
                 % (s, len(c), half, int(c.sum())))
        fp.write('module coef_rom_%d (input wire [%d:0] addr, output reg signed [17:0] data);\n' % (s, aw - 1))
        fp.write('    always @(*) begin\n        case (addr)\n')
        for j in range(half):
            sign = '-' if c[j] < 0 else ''
            fp.write("            %d'd%d: data = %s18'sd%d;\n" % (aw, j, sign, abs(int(c[j]))))
        fp.write("            default: data = 18'sd0;\n        endcase\n    end\nendmodule\n\n")
print('wrote interp_coeffs.v')

with open('interp_coeffs.txt', 'w', encoding='ascii', newline='\n') as fp:
    for c in coeffs:
        fp.write(' '.join(str(int(v)) for v in c) + '\n')
print('wrote interp_coeffs.txt')
