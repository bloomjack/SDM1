"""v1 ASRC (x16 cascade + Lagrange, bit-exact model) at 2*fs_out = 88.2 kHz, then a 191-tap
halfband (27-bit coefficients) 88.2 -> 44.1 kHz. Run next to asrc_resample_ref.py, asrc_model.py
and the v1 ROMs asrc_coef_1..4.v / asrc_lag_coef.v (all in rev H rtl/asrc)."""
import sys, os, numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import asrc_resample_ref as RR
from scipy.signal import remez, freqz
def hb(L, fs=88200.):
    N=(L+1)//2; g=remez(N,[0,2*20000/fs,0.5-1e-9,0.5],[1,0],weight=[1,1e-9],fs=1,maxiter=400)
    h=np.zeros(L); h[0::2]=g/2; h[(L-1)//2]=0.5; return np.round(h*2**27)/2**27
H=hb(191)
w,Hf=freqz(H,worN=1<<16,fs=88200.)
print("halfband 191: stopband >= 24.1 kHz %.1f dB" % (-20*np.log10(np.abs(Hf)[w>=24100].max())))
def fit(y,f,fs):
    t=np.arange(len(y))/fs; A=np.column_stack([np.sin(2*np.pi*f*t),np.cos(2*np.pi*f*t),np.ones_like(t)])
    c,*_=np.linalg.lstsq(A,y,rcond=None); return c, y-A@c
for fs_in,ft in [(96000.,30000.),(96000.,40000.),(48000.,23500.),(96000.,None),(48000.,None)]:
    n=np.arange(int(2*3000*fs_in/88200.)+2000)
    x=0.45*np.sin(2*np.pi*1000*n/fs_in) + (0.45*np.sin(2*np.pi*ft*n/fs_in) if ft else 0)
    y88=RR.resample([int(v) for v in np.round(x*((1<<25)-1))],fs_in,88200.).astype(float)
    y=np.convolve(y88,H,mode='valid')[::2][100:100+2048]
    c,r=fit(y,1000.,44100.); s=10*np.log10(np.sum(np.hypot(c[0],c[1])**2/2*len(y))/np.sum(r**2))
    msg=''
    if ft:
        fa=min(abs(44100.-ft) if ft<44100 else ft-44100, abs(88200.-ft))
        S=np.abs(np.fft.rfft(y*np.blackman(len(y)))); f=np.fft.rfftfreq(len(y),1/44100.); k=np.argmin(abs(f-fa))
        msg=', interferer alias at %.1f kHz: %.1f dBc' % (fa/1e3, 20*np.log10(S[k-3:k+4].max()/S[np.argmin(abs(f-1000))]))
    print("in %.0fk, 1 kHz + %s: SINAD (all residue) %.1f dB%s" % (fs_in/1e3, ('%.1f kHz' % (ft/1e3)) if ft else 'nothing', s, msg))
