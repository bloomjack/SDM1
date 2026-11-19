import numpy as np, sys
sys.path.insert(0,'.'); import asrc_tick_model as T
from spec_check import sinad
def go(n_ticks, GEAR_N, LOCK_N=4410, fs=48000., ppm=100., ACQ=10):
    nf=int(n_ticks*2560/(112.896e6/fs))+200
    F,L,R=T.make_stimulus(fs,ppm,nf)
    sv=T.Servo(LOCK_N=LOCK_N,GEAR_N=GEAR_N,ACQ_LOG2=ACQ)
    out,tr=T.run(F,L,R,500,n_ticks,sv)
    d=np.array([(i,a,b) for i,a,b in out if a is not None],dtype=np.int64)
    ph=np.array([t[1]*2**40+t[2]*2**16 for t in tr],dtype=float)  # not unwrapped; use e instead
    e=np.array([t[3] for t in tr])/2**40
    return d,e,sv
for n,g,acq,fs,ppm in [(200000,88200,10,48000.,100.),(200000,88200,6,48000.,100.),(200000,88200,10,44100.,-250.)]:
    d,e,sv=go(n,g,fs=fs,ppm=ppm,ACQ=acq)
    print(f"--- fs_in {fs:.0f} {ppm:+.0f} ppm, ACQ 2^{acq}, gear at {g} ticks")
    for a,b in [(44100,48196),(80000,84096),(130000,134096),(190000,194096)]:
        seg=d[(d[:,0]>=a)&(d[:,0]<b)]
        sL=sinad(seg[:,1].astype(float),997*(1+ppm*1e-6)*fs/48000*48000/fs,44100.)[0]; sR=sinad(seg[:,2].astype(float),7000*(1+ppm*1e-6),44100.)[0]
        print(f"  t={a/44100:.2f}s: SINAD L {sL:.1f} dB, R {sR:.1f} dB, max|e| {np.abs(e[a:b]).max():.4f}")
