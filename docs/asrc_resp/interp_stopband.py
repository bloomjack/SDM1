# Broadband stopband of the existing interpolator stages from interp_coeffs.v (Q1.17)
import re, sys, numpy as np
from scipy.signal import freqz
t=open(sys.argv[1] if len(sys.argv)>1 else 'interp_coeffs.v').read()
for m in re.split(r'module coef_rom_', t)[1:]:
    idx=int(m[0]); vals=[(-1 if s=='-' else 1)*int(v) for s,v in re.findall(r"\d+'d\d+: data = (-?)18'sd(\d+);", m)]
    c=np.array(vals,float); odd=np.concatenate([c,c[::-1]]); odd/=odd.sum()
    L=len(odd); N=2*L-1; h=np.zeros(N); h[0::2]=odd; h[N//2]=1.0
    w,H=freqz(h/2,worN=1<<17,fs=1.0); fsr=2**(idx+1); fst=(2**idx-0.4535)/fsr
    print(f"stage {idx}: {N} taps, worst stopband {20*np.log10(np.max(np.abs(H[w>=fst]))):.1f} dB")
