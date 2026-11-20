"""Error budget of the ASRC v2 kernel (float model): which knob limits in-band SINAD.
48 kHz -> 44.1 kHz, tone 19 kHz (worst) and 1 kHz, 0.5 FS."""
import numpy as np
FS_OUT=44100.
def design(fs_in, a_db, fc=None):
    fc = fc or FS_OUT/2
    df=max(fc-20000., fc*0.10); n=int(np.ceil((a_db-8.0)/(2.285*2*np.pi*df/fs_in))); n+=n&1
    k0=(n-1)/2.; beta=0.1102*(a_db-8.7)
    def h(x):
        s=2*fc/fs_in; x=np.asarray(x,float)
        w=np.where(np.abs(x)<=k0, np.i0(beta*np.sqrt(np.clip(1-(x/k0)**2,0,1)))/np.i0(beta),0.)
        return np.sinc(s*x)*s*w
    return n,k0,h
def run(fs_in,f0,a_db=80,P=16,interp='lin',cbits=None,mubits=None,exact=False,nout=3000):
    n,k0,h=design(fs_in,a_db); j=np.arange(n)
    tab=np.array([h(k0+i/P-j) for i in range(P+1)])
    if cbits: tab=np.round(tab*(1<<(cbits-1)))/(1<<(cbits-1))
    m=np.arange(nout)+400; u=m*fs_in/FS_OUT; n0=np.floor(u).astype(int)-int(np.floor(k0)); mu=u-np.floor(u)
    if mubits: mu=np.floor(mu*(1<<mubits))/(1<<mubits)
    x=0.5*np.sin(2*np.pi*f0*np.arange(n0.max()+n+4)/fs_in)
    y=np.empty(nout)
    for i in range(nout):
        if exact: c=h(k0+mu[i]-j)
        else:
            q=mu[i]*P; p=int(np.floor(q)); a=q-p
            if interp=='lin': c=tab[p]*(1-a)+tab[min(p+1,P)]*a
            else:   # quadratic (3-point Lagrange on phases p-1,p,p+1), table extended
                pm=max(p-1,0); pp=min(p+1,P); c=tab[p]+a*(tab[pp]-tab[pm])/2+a*a*(tab[pp]-2*tab[p]+tab[pm])/2
        y[i]=np.dot(c,x[n0[i]:n0[i]+n])
    t=np.arange(nout)/FS_OUT; A=np.column_stack([np.sin(2*np.pi*f0*t),np.cos(2*np.pi*f0*t),np.ones_like(t)])
    cc,*_=np.linalg.lstsq(A,y,rcond=None); r=y-A@cc
    return 10*np.log10(np.sum((A[:,:2]@cc[:2])**2)/np.sum(r**2))
cases=[("exact kernel, A=80 (kernel limit)",dict(exact=True)),
       ("exact kernel, A=120",dict(exact=True,a_db=120)),
       ("P=16 lin (current, float)",dict()),
       ("P=16 lin + mu 8 bit (RTL now)",dict(mubits=8)),
       ("P=16 lin + 18-bit coef + mu 8 bit",dict(mubits=8,cbits=18)),
       ("P=64 lin",dict(P=64)),("P=256 lin",dict(P=256)),("P=1024 lin",dict(P=1024)),
       ("P=256 lin, A=120, 24-bit coef, mu 24 bit",dict(P=256,a_db=120,cbits=24,mubits=24)),
       ("P=1024 lin, A=120, 24-bit coef, mu 24 bit",dict(P=1024,a_db=120,cbits=24,mubits=24))]
for lab,kw in cases:
    print(f"{lab:46s}: 1 kHz {run(48000.,1000.,**kw):6.1f} dB | 19 kHz {run(48000.,19000.,**kw):6.1f} dB")
