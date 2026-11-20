"""SINAD of the asrc_fd arithmetic (bit-exact RTL formula, ROM from file) on a resampled
sine: fs_in -> 44.1 kHz, exact ratio; mu quantised to MUB bits (RTL: 8 = 4 phase + 4 frac)."""
import re, numpy as np, sys
src=open('asrc_fd_coef.v').read()
R={}
for m in re.finditer(r"rom(\d)\[(\d+)\] = (-?)18'sd(\d+);",src):
    R.setdefault(int(m.group(1)),{})[int(m.group(2))]=int(m.group(4))*(-1 if m.group(3) else 1)
N={0:110,1:220,2:112}; SH={0:7,1:8,2:7}; K0={0:54.5,1:109.5,2:55.5}
TAB={k:np.array([[R[k].get((p<<SH[k])+j,0) for j in range(N[k])] for p in range(17)],dtype=np.int64) for k in R}
def y_fx(x,ks,n0,mu_full,FB):
    """FB = fraction bits between phases (RTL: 4). Uses the RTL formula generalised."""
    q=int(mu_full*16*(1<<FB)); p,f=q>>FB,q&((1<<FB)-1)
    w=x[n0:n0+N[ks]]
    c0=TAB[ks][p]; c1=TAB[ks][p+1]
    A=int(np.dot(c0,w)); B=int(np.dot(c1-c0,w))
    return (A+((B*f+(1<<(FB-1)))>>FB)+65536)>>17
def sinad(y,f,fs):
    t=np.arange(len(y))/fs; A=np.column_stack([np.sin(2*np.pi*f*t),np.cos(2*np.pi*f*t),np.ones_like(t)])
    c,*_=np.linalg.lstsq(A,y,rcond=None); r=y-A@c
    return 10*np.log10(np.sum((A[:,:2]@c[:2])**2)/np.sum(r**2))
for fs_in,ks in [(48000.,0),(96000.,1),(32000.,2)]:
    for f0 in (1000.,10000.,19000.):
        if f0 > 0.45*fs_in*0.9 and ks==2: continue
        nout=3000; m=np.arange(nout)+400; u=m*fs_in/44100.0
        n0=np.floor(u).astype(int)-int(np.floor(K0[ks])); mu=u-np.floor(u)
        x=np.round(0.5*((1<<25)-1)*np.sin(2*np.pi*f0*np.arange(n0.max()+N[ks]+4)/fs_in)).astype(np.int64)
        res=[]
        for FB in (4,8,16):
            y=np.array([y_fx(x,ks,n0[i],mu[i],FB) for i in range(nout)],dtype=float)
            res.append(f"FB={FB:2d} (mu {4+FB} bit): {sinad(y,f0,44100.):6.1f} dB")
        print(f"fs_in {fs_in/1e3:.0f}k K{ks} {f0/1e3:4.0f} kHz: "+" | ".join(res))
