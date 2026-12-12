# SDM book actions - Pavan / Schreier / Temes, 2nd ed.

Date: 2026-12-08
Source: `C:\Users\HOME\Downloads\Telegram Desktop\Shanthi_Pavan,_Richard_Schreier.pdf`
("Understanding Delta-Sigma Data Converters", 2nd ed., Wiley-IEEE, 2017)

The practical plan from the book review was executed:

1. NTF / MSA / idle-tone audit of `sdm_core.v` (Ch. 4, App. B).
2. Appendix A spectral estimator, re-measuring the MBD capture.
3. Interpolation/decimation review (Ch. 14).
4. DWA/mismatch note (Ch. 6/13) - no RTL change.

No RTL was changed. Release `0x09F3` and the verified signal chain are untouched.

## Tools added

* `rtl/tools/spec_est.py` - Appendix A estimator: rect/Hann/Hann^2/Blackman-Harris,
  sine-scaled FFT, NBW, signal bins, in-band integration, averaging, SNR/SINAD/THD/SFDR.
* `rtl/tools/ntf_check.py` - NTF of `sdm_core` from its coefficients, comparison with
  `synthesizeNTF`/CLANS, ideal SNDR, MSA sweep, DC/low-level spurs with/without TPDF.
* `rtl/tools/interp_check.py` - x128 halfband cascade impulse response: DC gain,
  20 kHz droop, worst image in 24.1 kHz..1 MHz.
* `rtl/tools/dec2_check.py` - 43-tap 2:1 decimator response (passband, alias band).

`ntf_check.py` needs Python 3.10 with `python-deltasigma` + `pds_compat`
(the shim is imported before `deltasigma`). `spec_est.py` needs only numpy + wave.

## 1. NTF / MSA / idle tones

Command: `py -3.10 rtl/tools/ntf_check.py --fast`

Current coefficients (from `sdm_core.v`):

```
B1_0=-1.00000  A1_0=-0.84979
B1_1=-1.99982  A1_1=-1.88007  B2_1=+1.00000  A2_1=+0.90503
B1_2=-1.99950  A1_2=-1.74591  B2_2=+1.00000  A2_2=+0.76910
STF(1) = 1.000000
|NTF|inf = 1.300
in-band NTF rms = -109.3 dB, peak = -106.1 dB
```

Result: the current coefficients **are** the canonical
`synthesizeNTF(5, OSR=128, opt=1, H_inf=1.3)` design. `opt=0/1` and
`H_inf=1.3/1.5/1.6` variants do not improve the measured ideal SNDR at the same
conditions; the in-band NTF rms changes, but the digital result is already far
above the AK4499EX floor.

Ideal float simulation (nlev=127, 5 kHz bin-centred, -3 dBFS):

* 32768 codes: **SNR/SINAD 146.1 dB**, THD -163.8 dBc.
* 1M codes (existing `sdm_pds_check.py` golden): **156.5 dB**.

MSA sweep (2^14 codes, 5 kHz bin-centred): the state maximum `xmax` stays
around 0.5 up to 0.95 FS and jumps to 5.65 at 1.00 FS. MSA is therefore about
**0.95 FS**; the 0.805 input mapping (AK4499EX 0 dBr) is safe.

Idle/low-level spurs (Blackman-Harris, DC and signal bins removed), dBFS,
without / with TPDF at 1 LSB:

```
DC 0        no spur      / -173.8
DC +1 LSB   -184.6       / -173.6
DC +2 LSB   -182.5       / -173.2
-100 dBFS   -185.9       / -173.2
-120 dBFS   -191.0       / -172.1
-140 dBFS   -185.8       / -172.4
```

TPDF at 1 LSB **raises** the floor and does not remove a tone; no dither is
needed. All spurs are below -180 dBFS without dither, far below the DAC.

CLANS (`Q=126, rmax=0.90`) returned `|NTF|inf=32`, i.e. not a usable NTF for
this loop; it was not adopted. The canonical `synthesizeNTF` result is the
reference.

Decision: **no `sdm_core` coefficient change**. Digital 146-156 dB is already
below the AK4499EX 135 dB DR / -124 dB THD floor; changing the NTF would not be
audible and would invalidate the verified fixed-point behaviour.

## 2. Appendix A measurement of the MBD capture

Command:

```
py -3.10 rtl/tools/spec_est.py docs\captures_2026-12-02\mbd_dg.wav \
    --tone 997 --window blackman-harris --sigbins 9 --nfft 8192
```

Result (997 Hz tone, -7.87 dBFS rms):

```
NBW = 2.0046 bins = 10.79 Hz
SNR = SINAD = 92.43 dB
THD = -125.56 dBc
SFDR = -101.41 dBc at 1033.6 Hz
```

The same capture with Hann and the nominal 3 signal bins gives only 28.6 dB;
Hann^2 gives 43.5 dB. This is the Appendix A warning: the window skirt convolves
with the large out-of-band shaped noise and fills the in-band notch. For a
high-order OSR128 modulator, and for a capture whose tone is **not** bin-centred,
use Hann^2 or Blackman-Harris with the full main lobe (5 or 9 bins). The 92.4 dB
is capture/LA limited, not the SDM (which is 146-156 dB in simulation).

This also means the earlier ad-hoc FFT numbers (rectangular window, no NBW) may
have been pessimistic by tens of dB; use `spec_est.py` for future reports.

## 3. Interpolation cascade (Ch. 14)

Command: `py -3.10 rtl/tools/interp_check.py`

`interp_coeffs.txt` has 7 stages; stored odd-phase coefficients 100/18/14/12/12/12/12,
full prototypes 201/37/29/25/25/25/25 taps, each `sum(c)=131072` (Q1.17 gain 1).

Float cascade impulse response:

```
DC gain       +0.00 dB
droop @20 kHz -0.000 dB
worst image   -90.3 dB at 29.8 kHz (24.1 kHz .. 1 MHz)
```

The passband is clean. The worst image is **not** the ~140 dB of the Kaiser
prototype; it is about -90 dB in the float model. This is consistent with the
odd-phase passthrough of each halfband stage carrying the previous-stage images
to the next stage; the prototype image-rejection printout in `interp_design.py`
looks at the prototype, not at the cascade's odd phase.

This needs a follow-up before any coefficient change:

* confirm whether the RTL/model odd-phase scaling and delay are exactly the
  intended polyphase halfband (the RTL `odd_r <= doa` and the model
  `odd = y` are the suspects);
* compare the cascade response with an RTL simulation capture at the interp
  output, not only the SDM output;
* if -90 dB is real, either use a filtered odd phase or accept it only if the
  in-band result is not affected. The capture's 92.4 dB is suspiciously close
  to -90 dB and may be image-limited rather than LA-limited.

No RTL change was made; the release remains 0x09F3.

### Decimator (asrc_dec2, 176.4/192 kHz path)

Command: `py -3.10 rtl/tools/dec2_check.py`

43 taps, `sum(h)=1.000000000`, `2*sum(c)+centre=2^26` exactly.

```
fs 192000: passband min -6.3e-07 dB, alias max -142.8 dB at 80.1 kHz
fs 176400: passband min -6.3e-07 dB, alias max -142.8 dB at 73.6 kHz
```

Matches the `asrc_dec2.v` header (-142.8 dB at both rates); the passband is
flat to 6.3e-7 dB. No decimator coefficient change is needed.

### RTL confirmation and root cause

`tb_interp` was run against the current RTL:

```
inputs=256 outputs=32768 mismatches=0
RESULT: PASS (bit-exact x128 cascade)
```

So the -90 dB is **in the RTL**, not a model artifact. The cause is the
18-bit coefficient quantization, not the odd-phase structure:

| coefficient precision | worst image (24.1 kHz..1 MHz) |
|---|---|
| 18-bit Q1.17 (current) | -90.3 dB |
| 20-bit | -109.0 dB |
| 24 fractional bits, 25-bit signed (Q1.23) | -123.6 dB |
| 26-bit | -123.6 dB |
| float | -123.6 dB |

The 18-bit coefficients are the limit; the cascade's own limit is about
-123.6 dB at 65.8 kHz (not 140 dB). The 24-bit design reaches that limit.

### Fix plan (separate change, not applied)

To recover ~33 dB of image rejection:

* regenerate `interp_coeffs.v/.txt` with **24 fractional bits (25-bit signed Q1.23)** coefficients
  (`interp_design.py`: `FC=23`, `TARGET_SUM=1<<23`);
* `hb_stage`: 25-bit coefficient port/ROM, split the 26-bit history sum into
  18+9 bits and use two 27x18 products per MAC (the DSP already has 2 clocks per
  MAC), widen the accumulator to ~60 bits, shift by 23;
* keep the SCALE/gain path (18-bit gain, 26-bit sample) on the same DSP;
* update `dt_model_st.py` (`FC=23`), regenerate `interp_in/out/golden`, run
  `tb_interp` and the full regression, then a build/timing check.

This changes the verified release; it must be a separate build, not 0x09F3.

## 4. DWA / mismatch (Ch. 6/13)

The 7-bit MBD goes to the AK4499EX, whose internal DWA handles element
mismatch. We cannot change it. Understanding the book's DWA/A-DWA/butterfly
topologies is useful if a future FPGA DEM is added, but there is no hardware
DAC board available to measure mismatch tones. No change.

## Decisions

* Keep `sdm_core` coefficients (canonical synthesizeNTF(5,128,1,1.3), STF=1).
* Keep dither **off**; measured tones are below -180 dBFS.
* Keep the current interp coefficients for now; the -90 dB image is confirmed
  as 18-bit coefficient quantization. The 24-bit fix is specified above as a
  separate change.
* Keep the 43-tap dec2 decimator; it meets -142.8 dB alias rejection.
* Use `spec_est.py` (Blackman-Harris or Hann^2 for captures) for all future
  SNR/THD reports; do not use rectangular windows.
* Release 0x09F3 and the verified signal chain are unchanged.

## Reproduce

```
py -3.10 rtl/tools/ntf_check.py --fast
py -3.10 rtl/tools/spec_est.py docs\captures_2026-12-02\mbd_dg.wav --tone 997 --window blackman-harris --sigbins 9 --nfft 8192
py -3.10 rtl/tools/interp_check.py
py -3.10 rtl/tools/dec2_check.py
```

