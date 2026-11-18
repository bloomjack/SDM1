import numpy as np
from scipy.signal import firwin, freqz
# Halfband x2 stages for an ASRC upsampler, normalized to f_in. Passband 0..0.4535 f_in (20 kHz @ 44.1k).
# Stage s works at fs_s = 2^s f_in; images to kill: from (2^(s-1) f_in*2 - 0.4535 f_in) upward.
def kaiser_beta(A): return 0.1102*(A-8.7)
def design(ntaps, beta):
    h = firwin(ntaps, 0.5, window=('kaiser', beta))   # cutoff at fs/4 -> halfband
    return h/np.sum(h)*2 if False else h
def stopband(h, fp_norm, fs_norm):
    # fp_norm, fs_norm: passband edge and stopband start as fraction of stage sample rate
    w, H = freqz(h, worN=1<<16, fs=1.0)
    sb = H[w >= fs_norm]; pb = H[w <= fp_norm]
    return 20*np.log10(np.max(np.abs(sb))), 20*np.log10(np.max(np.abs(pb)))-20*np.log10(np.min(np.abs(pb)))
print("Kaiser beta for A dB:", {A: round(kaiser_beta(A),2) for A in (110,117.6,120,130,135,140)})
print("A achieved by beta 11 / 12:", round(11/0.1102+8.7,1), round(12/0.1102+8.7,1), "dB")
for s in (1,2,3,4):
    fsr = 2**s                         # stage output rate in units of f_in
    fp = 0.4535/fsr; fst = (2**(s-1)*2 - 0.4535)/fsr if s>1 else (1-0.4535)/fsr
    if s==1: fst=(1-0.4535)/2
    else: fst=(2**(s-1) - 0.4535)/fsr   # images of the band around 2^(s-1) f_in
    dfn = fst-fp
    for A in (130,):
        beta=kaiser_beta(A+3)          # +3 dB margin
        N = int(np.ceil((A+3-7.95)/(14.36*dfn)))+1
        N = N + (3 - N%4) % 4          # halfband length 4k+3
        while True:
            h=design(N,beta); a,rip=stopband(h,fp,fst)
            if a < -A: break
            N+=4
        print(f"stage {s}: fs={fsr} f_in, passband<= {fp:.4f}, stopband>= {fst:.4f} (norm), taps {N} (nonzero ~{(N+1)//2+1}, folded MACs ~{(N+1)//4+1}), stopband {a:.1f} dB, ripple {rip:.2e} dB")
        np.save(f"hb{s}.npy", h)
