"""SINAD of tick-mode output (model or RTL dump): fit sine with fine frequency search."""
import numpy as np, sys
def sinad(y, f0, fs):
    best=None
    for f in np.linspace(f0*(1-3e-4), f0*(1+3e-4), 601):
        t=np.arange(len(y))/fs
        A=np.column_stack([np.sin(2*np.pi*f*t),np.cos(2*np.pi*f*t),np.ones_like(t)])
        c,*_=np.linalg.lstsq(A,y,rcond=None); r=y-A@c; p=np.sum(r**2)
        if best is None or p<best[0]: best=(p,f,c,r)
    p,f,c,r=best
    return 10*np.log10(np.sum((np.hypot(c[0],c[1]))**2/2*len(y))/p), f, np.hypot(c[0],c[1])/(0.5*((1<<25)-1))
f=sys.argv[1] if len(sys.argv)>1 else 'golden_tick/tick_out.txt'
start=int(sys.argv[2]) if len(sys.argv)>2 else 600
d=np.loadtxt(f,comments='#',dtype=np.int64); d=d[d[:,0]>=start]
for col,f0,name in [(1,997.0,'L'),(2,7000.0,'R')]:
    s,ff,a=sinad(d[:,col].astype(float), f0*(1+1e-4)*48000/48000, 44100.0)
    print(f"{name}: {len(d)} samples from tick {start}: SINAD {s:.1f} dB, f={ff:.4f} Hz, amp {20*np.log10(a):+.4f} dB")
