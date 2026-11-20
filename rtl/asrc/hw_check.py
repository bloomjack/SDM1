import sys, numpy as np; sys.path.insert(0,'.')
import asrc_tick_model as TM, asrc_88k_model as VM
def fitf(y,f,fs):
    y=np.asarray(y,float); t=np.arange(len(y))/fs
    A=np.column_stack([np.sin(2*np.pi*f*t),np.cos(2*np.pi*f*t),np.ones_like(t)])
    c,*_=np.linalg.lstsq(A,y,rcond=None); r=y-A@c
    return 10*np.log10(np.sum((A[:,:2]@c[:2])**2)/np.sum(r**2))
for FS_IN,PPM in [(48000.,100.),(44100.,-250.)]:
    NT=150000
    F,L,R=TM.make_stimulus(FS_IN,PPM,int(NT*2560/(112.896e6/FS_IN))+400)
    sv=TM.Servo()                       # hardware defaults: ACQ 2^10, LOCK 4410, GEAR 88200
    out,tr,bad,sL,sR=VM.run88(F,L,R,500,NT,sv)
    d={i:(a,b) for i,a,b in out if a is not None}
    for a0 in (44100,95000,140000):
        seg=[d[i] for i in range(a0,a0+4096) if i in d]
        yl=[s[0] for s in seg]; yr=[s[1] for s in seg]
        print("fs_in %.1fk %+d ppm, t=%.2f s: L 997 Hz %.1f dB, R 7 kHz %.1f dB (exact-frequency fit), window rejects %d"
              % (FS_IN/1e3, PPM, a0/44100., fitf(yl,997*(1+PPM*1e-6),44100.), fitf(yr,7000*(1+PPM*1e-6),44100.), bad))
