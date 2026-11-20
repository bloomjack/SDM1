"""Vectors for tb_asrc_fd_b.v (verifier): bit-exact reference of asrc_fd straight from the
ROM file + the RTL formula, and the linear-ramp criterion y ~ S*(n0 + k0 + mu)."""
import re, numpy as np, sys
src=open(sys.argv[1] if len(sys.argv)>1 else 'asrc_fd_coef.v').read()
ROM={}
for m in re.finditer(r"rom(\d)\[(\d+)\] = (-?)18'sd(\d+);",src):
    ROM.setdefault(int(m.group(1)),{})[int(m.group(2))]=int(m.group(4))*(-1 if m.group(3) else 1)
N={0:110,1:220,2:112}; SH={0:7,1:8,2:7}
def rtl(hist,ks,n0,mu):
    p,f=mu>>4,mu&15; base=p<<SH[ks]; st=1<<SH[ks]; A=B=0
    for j in range(N[ks]):
        x=hist[(n0+j)&255]; c0=ROM[ks].get(base+j,0); c1=ROM[ks].get(base+st+j,0)
        A+=c0*x; B+=(c1-c0)*x
    y=(A+((B*f+8)>>4)+65536)>>17
    return max(-(1<<25),min((1<<25)-1,y))
rng=np.random.default_rng(5)
vec=[]
# 1) ramps: x[m] = S*(m - 128) on 256 entries (no wrap inside a window starting at n0=0..)
ramps=[]
for S in (1000, -3000, 30000):
    h=[S*(m-128) for m in range(256)]
    ramps.append(h)
# 2) random full scale
rnd=[int(v) for v in rng.integers(-(1<<25),1<<25,256)]
# 3) sine 997 Hz @ 48k (for K48) at 0.9 FS
sin=[int(round(0.9*((1<<25)-1)*np.sin(2*np.pi*3000*m/48000.0))) for m in range(256)]
H=[ramps[0],ramps[1],ramps[2],rnd,sin]
open('fd_hist.txt','w').write('\n'.join(' '.join(str(v) for v in h) for h in H)+'\n')
K0={0:54.5,1:109.5,2:55.5}
with open('fd_vec.txt','w') as f:
  for ch in (0,1):
    for hi0 in range(5):
        hi = hi0 if ch == 0 else (hi0 + 2) % 5          # R channel holds a different history
        for ks in (0,1,2):
            for n0 in ((0,20) if hi<3 else (0,37,200)):
                for mu in ((0,15,16,100,127,128,200,255) if hi<4 else range(0,256,17)):
                    y=rtl(H[hi],ks,n0,mu)
                    lin = (H[hi][0] + 0) if False else None
                    ideal = (H[hi][1]-H[hi][0])*(n0+K0[ks]+mu/256.0)+H[hi][0] if hi<3 else 0
                    f.write('%d %d %d %d %d %d %d %d\n'%(hi0,ch,hi,ks,n0,mu,y,int(round(ideal))))
print("vectors:",sum(1 for _ in open('fd_vec.txt')))
