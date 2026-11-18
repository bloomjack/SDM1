# Lagrange/Farrow interpolation error at a dense rate, uniform random fractional delay (Monte Carlo)
import numpy as np
rng=np.random.default_rng(1)
def lagr_w(M, mu):
    k=np.arange(-(M//2-1), M//2+1); w=np.ones((len(mu),M))
    for i,ki in enumerate(k):
        for j,kj in enumerate(k):
            if i!=j: w[:,i]*=(mu-kj)/(ki-kj)
    return k,w
def snr(M,r,n=200000):
    t=rng.uniform(100,1e6,n); n0=np.floor(t); mu=t-n0; k,w=lagr_w(M,mu); ph=rng.uniform(0,2*np.pi)
    x=np.sin(2*np.pi*r*(n0[:,None]+k[None,:])+ph); e=np.sum(w*x,1)-np.sin(2*np.pi*r*t+ph)
    return 10*np.log10(np.mean(e**2)/0.5)
for os_ in (8,16,32):
    r=0.4535/os_; print(f"x{os_}: "+" | ".join(f"{M} taps: {snr(M,r):.1f} dB" for M in (4,6,8)))
