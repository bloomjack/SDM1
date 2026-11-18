# delay-modulation budget, phase-detector noise through a 1 Hz 2nd-order loop, mu width, ratio counting
import numpy as np
f=20e3; T16=1/705.6e3
for lvl in (-130,-140): print(f"{lvl} dB @20k: broadband jitter <= {10**(lvl/20)/(2*np.pi*f)*1e12:.2f} ps rms")
for name,step in (("FIFO fill",1/44100),("LRCK timestamp 112.896 MHz",1/112.896e6)):
    S=(step/np.sqrt(12))**2/(44100/2); at10=np.sqrt(S*(1/10)**4)
    print(f"{name}: sideband at 10 Hz offset (1 Hz bin) at 20 kHz: {20*np.log10(2*np.pi*f*at10):.0f} dB")
for B in (16,18,20,24): print(f"mu {B} bits: {20*np.log10(2*np.pi*f*(T16/2**B)/np.sqrt(12)):.0f} dB")
