"""Servo model (verifier): fs_out ticks every 2560 clk (112.896 MHz / 44.1k); input frames
from asrc_pd timestamps (1-clk quantised, +-1 clk jitter). Dense index of input k = 16k.
e = W_est(t_tick) - 4 - S_T - phi   (dense units),  W_est = 16*(k_last + (t - ts_last)/P_est)
R = R0 + (e >> KP) + (I >> KI_), I += e   (shifts only).  Reports lock time, S, R ppm jitter."""
import numpy as np, sys
CLK=112.896e6; PO=2560; FR=40; ONE=1<<FR
def run(fs_in, ppm, KP=12, KI=26, S_T=48, secs=12.0, jitter=1, seed=1, DEC=1, GEAR=None):
    rng=np.random.default_rng(seed)
    Pin_true=CLK/(fs_in*(1+ppm*1e-6))
    # R0 from the first 64 measured periods (integer clk), preset phi so that e=0
    P_est=np.mean([round(Pin_true*(i+1))-round(Pin_true*i) for i in range(64)])
    R0=int(round(16*PO/P_est*ONE)); R=R0; I=0
    Rideal=16*PO/Pin_true
    nt=int(secs*CLK/PO); k_last=0; t_frames=0.0
    acc_e=0; phi=None; S_log=[]; R_log=[]; e_log=[]; PH=[]
    next_frame=Pin_true*100        # start after 100 frames
    k=100; ts_last=round(next_frame)+int(rng.integers(-jitter,jitter+1)); next_frame+=Pin_true
    for i in range(nt):
        t=200*Pin_true+i*PO
        while next_frame<=t:
            k+=1; ts_last=round(next_frame)+int(rng.integers(-jitter,jitter+1)); next_frame+=Pin_true
        W_est=16*(k+(t-ts_last)/P_est)                      # what the servo computes
        W_true=16*k+16                                      # samples really written (burst after frame)
        if phi is None: phi=int((W_est-4-S_T)*ONE)
        e=(W_est-4-S_T)-phi/ONE
        ei=int(e*ONE)
        if GEAR and i==int(GEAR[0]*CLK/PO):
            I=(I>>KI)<<GEAR[2]; KP,KI=GEAR[1],GEAR[2]     # keep the integrator's R contribution
        if DEC==1:
            I+=ei; R=R0+(ei>>KP)+(I>>KI)
        else:
            acc_e=(acc_e if i%DEC else 0)+ei
            if i%DEC==DEC-1:
                em=acc_e//DEC; I+=em; R=R0+(em>>KP)+(I>>KI)
        n=phi>>FR; S=(W_true-1)-(n+3)
        S_log.append(S); R_log.append(R/ONE); e_log.append(e)
        phi+=R
        PH.append(phi/ONE)
        # P_est tracking (slow average of measured period) - here fixed after acquisition
    S_log=np.array(S_log); R_log=np.array(R_log); e_log=np.array(e_log)
    last=slice(int(len(R_log)*0.75),None)
    ppm_err=(np.mean(R_log[last])/Rideal-1)*1e6
    rj=np.std(R_log[last]/Rideal)*1e6
    lock=np.argmax(np.abs(e_log)<0.05) if np.any(np.abs(e_log)<0.05) else -1
    print(f"fs_in {fs_in/1e3:.1f}k {ppm:+5.0f}ppm KP={KP} KI={KI} DEC={DEC}: S min/max {S_log.min()}/{S_log.max()} (ring 128: need S<=122, >=0), "
          f"R mean err {ppm_err:+.3f} ppm")
    ph=np.array(PH); x=np.arange(len(ph)); q=slice(len(ph)//2,None)
    c=np.polyfit(x[q],ph[q],1); r=ph[q]-np.polyval(c,x[q]); t_ns=r/(16*fs_in)*1e9
    F=np.abs(np.fft.rfft(t_ns*np.hanning(len(t_ns))))**2; f=np.fft.rfftfreq(len(t_ns),1/44100.)
    print(f"    phase deviation of phi: {np.std(t_ns)*1e3:.1f} ps rms / {np.abs(t_ns).max()*1e3:.0f} ps peak, "
          f"power above 10 Hz {100*F[f>10].sum()/F.sum():.2f} %")
import sys
for fs,ppm in [(44100.,100),(48000.,-300)]:
    run(fs,ppm,KP=12,KI=26,secs=16.0,GEAR=(3.0,15,32))
