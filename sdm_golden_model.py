# ============================================================================
#  SDM GOLDEN MODEL — эталон модулятора AK4499EX + генератор golden-векторов
#  Конфигурация: Fs=44100, OSR=128, порядок 5, H_inf=1.3, квантователь 7 бит
#
#  Назначение: bit-exact эталон для верификации HDL-реализации sdm_core.
#  Запуск: python3 sdm_golden_model.py  (или одной ячейкой в Colab)
#  На выходе: контрольные характеристики + файл golden_vectors.txt
#
#  КОНТРОЛЬНЫЕ ЗНАЧЕНИЯ (подтверждены прогоном, должны совпасть):
#    ||NTF||inf   = 1.300000
#    SNDR @-3dBFS = 156.5 дБ
#    THD          = -165.8 дБ
#    коэфф sec0: b1=1C000 a1=1C99D
#    коэфф sec1: b1=18003 a1=187AD b2=04000 a2=039EC
#    коэфф sec2: b1=18008 a1=19043 b2=04000 a2=03139
# ============================================================================
import numpy as np, hashlib
from scipy import signal
try:
    from numba import njit
except ImportError:
    def njit(**k):
        def d(f): return f
        return d

# ----- конфигурация (финальная) -----
FS_BASE=44100.0; OSR=128; ORDER=5; H_INF=1.3; N_BITS=7
FRAC_C=14; FRAC_S=22; CLAMP_LSB=2.0
FS_MOD=FS_BASE*OSR; K_MAX=2**(N_BITS-1)-1; F_BAND=FS_BASE/2

# ----- синтез NTF -----
OPT_ZEROS={5:[0.0,0.538469310,0.906179846]}
def ntf_zeros(order,osr):
    z=[]
    for a in OPT_ZEROS[order]:
        w=np.pi*a/osr
        z+=[1.0+0j] if a==0 else [np.exp(1j*w),np.exp(-1j*w)]
    return np.array(z[:order],dtype=complex)
def resp(zeros,poles,w):
    ejw=np.exp(1j*w)[:,None]
    return np.prod(ejw-zeros[None,:],axis=1)/np.prod(ejw-poles[None,:],axis=1)
def synth_ntf(order,osr,h_inf):
    zeros=ntf_zeros(order,osr); w=np.linspace(0,np.pi,8192)
    def hinf(wc):
        _,a=signal.butter(order,wc,btype='high',output='ba'); p=np.roots(a)
        return np.max(np.abs(resp(zeros,p,w))),p
    lo,hi=1e-5,0.999
    for _ in range(200):
        m=0.5*(lo+hi)
        if hinf(m)[0]<h_inf: lo=m
        else: hi=m
    ach,poles=hinf(0.5*(lo+hi))
    return dict(zeros=zeros,poles=poles,h_inf=ach,B=np.poly(zeros).real,A=np.poly(poles).real)
NTF=synth_ntf(ORDER,OSR,H_INF)

# ----- каскад секций (симметричные числители удерживают нули на окружности) -----
def to_sections(ntf):
    z,p=ntf['zeros'],ntf['poles']
    zc=[x for x in z if x.imag>1e-15]; zr=[x for x in z if abs(x.imag)<=1e-15]
    pc=sorted([x for x in p if x.imag>1e-15],key=lambda t:-abs(t))
    pr=[x for x in p if abs(x.imag)<=1e-15]; s=[]
    for i in range(len(zr)):
        s.append(dict(kind='first',b1=-zr[i].real,b2=0.0,a1=-pr[i].real,a2=0.0))
    for i in range(len(zc)):
        s.append(dict(kind='biquad',b1=-2*zc[i].real,b2=1.0,a1=-2*pc[i].real,a2=abs(pc[i])**2))
    return s
SECS=to_sections(NTF)
B1=np.array([s['b1'] for s in SECS]); B2=np.array([s['b2'] for s in SECS])
A1=np.array([s['a1'] for s in SECS]); A2=np.array([s['a2'] for s in SECS])

# ----- квантование коэффициентов в Q3.14 -----
Q=1<<FRAC_C
Bi1=np.round(B1*Q).astype(np.int64); Bi2=np.round(B2*Q).astype(np.int64)
Ai1=np.round(A1*Q).astype(np.int64); Ai2=np.round(A2*Q).astype(np.int64)
CLAMP_I=np.int64(round(CLAMP_LSB*(1<<FRAC_S)))

# ----- ядро модулятора (fixed-point, это и есть эталон HDL) -----
# Структура: error-feedback, каскад секций, f = сумма первых состояний секций.
# Все секции с b0=1 -> сквозной проход каскада = 1 -> алгебраической петли нет.
@njit(cache=True)
def sdm(x_int,b1,b2,a1,a2,k_max,clamp_i,frac_s,frac_c):
    N=x_int.shape[0]; M=b1.shape[0]
    s1=np.zeros(M,dtype=np.int64); s2=np.zeros(M,dtype=np.int64)
    kout=np.empty(N,dtype=np.int32); cc=0
    hc=np.int64(1)<<(frac_c-1); hs=np.int64(1)<<(frac_s-1)
    for n in range(N):
        f=np.int64(0)
        for i in range(M): f+=s1[i]
        y=x_int[n]+f
        k=(y+hs)>>frac_s          # квантователь: round-half-up, затем клип ±63
        if k>k_max: k=k_max
        elif k<-k_max: k=-k_max
        v=np.int64(k)<<frac_s; e=v-y; u=e
        for i in range(M):
            o=u+s1[i]
            s1[i]=((b1[i]*u+hc)>>frac_c)-((a1[i]*o+hc)>>frac_c)+s2[i]
            s2[i]=((b2[i]*u+hc)>>frac_c)-((a2[i]*o+hc)>>frac_c)
            u=o
        for i in range(M):        # кламп состояний ±2 LSB
            if s1[i]>clamp_i: s1[i]=clamp_i; cc+=1
            elif s1[i]<-clamp_i: s1[i]=-clamp_i; cc+=1
            if s2[i]>clamp_i: s2[i]=clamp_i; cc+=1
            elif s2[i]<-clamp_i: s2[i]=-clamp_i; cc+=1
        kout[n]=k
    return kout,cc

def run(x):
    xi=np.round(x*K_MAX*(1<<FRAC_S)).astype(np.int64)
    k,cc=sdm(xi,Bi1,Bi2,Ai1,Ai2,np.int64(K_MAX),CLAMP_I,np.int64(FRAC_S),np.int64(FRAC_C))
    return k

# ----- контрольная характеризация (SNDR на тоне -3 dBFS) -----
N=1<<20
kc=int(round(1001.0*N/FS_MOD)) | 1
f0=kc*FS_MOD/N
x=10**(-3.0/20)*np.sin(2*np.pi*kc*np.arange(N)/N)
k=run(x); v=k.astype(np.float64)/K_MAX
w=signal.windows.blackmanharris(N)
Px=np.abs(np.fft.rfft(x*w))**2; Pr=np.abs(np.fft.rfft((v-x)*w))**2
fax=np.fft.rfftfreq(N,1/FS_MOD); df=FS_MOD/N; ks=int(round(f0/df))
Psig=Px[ks-12:ks+13].sum()
band=(fax>=20)&(fax<=F_BAND); used=np.zeros(len(Pr),bool)
def take(c):
    i=np.arange(max(c-12,0),min(c+12,len(Pr)-1)+1); used[i]=True; return Pr[i].sum()
take(ks); Ph=0.0
for h in range(2,20):
    if h*f0>F_BAND: break
    Ph+=take(int(round(h*f0/df)))
Pn=Pr[band&(~used)].sum()
sndr=10*np.log10(Psig/(Pn+Ph)); thd=10*np.log10(Ph/Psig)

print("="*60)
print("КОНТРОЛЬНЫЕ ХАРАКТЕРИСТИКИ (сверить с эталоном)")
print("="*60)
print(f"  ||NTF||inf   : {NTF['h_inf']:.6f}")
print(f"  SNDR @-3dBFS : {sndr:.1f} дБ")
print(f"  THD          : {thd:.1f} дБ")
print(f"  коэфф Q3.14 hex:")
for i,s in enumerate(SECS):
    print(f"    sec{i}: b1={Bi1[i]&0x1FFFF:05X} a1={Ai1[i]&0x1FFFF:05X}"
          + (f" b2={Bi2[i]&0x1FFFF:05X} a2={Ai2[i]&0x1FFFF:05X}" if s['kind']=='biquad' else ""))

# ----- экспорт golden-векторов для bit-exact сверки HDL -----
NG=1<<16
xg=10**(-3.0/20)*np.sin(2*np.pi*(int(round(1001.0*NG/FS_MOD))|1)*np.arange(NG)/NG)
xg_int=np.round(xg*K_MAX*(1<<FRAC_S)).astype(np.int64)
kg=run(xg)
with open('golden_vectors.txt','w') as fp:
    fp.write(f"# SDM golden vectors OSR={OSR} order={ORDER} Hinf={H_INF}\n")
    fp.write(f"# FRAC_S={FRAC_S} FRAC_C={FRAC_C} K_MAX={K_MAX} CLAMP={int(CLAMP_I)}\n")
    fp.write(f"# B1={list(Bi1)} B2={list(Bi2)} A1={list(Ai1)} A2={list(Ai2)}\n")
    fp.write("# x_int k_out  (каждая строка: вход int, ожидаемый код ЦАП)\n")
    for i in range(NG):
        fp.write(f"{xg_int[i]} {kg[i]}\n")

with open('golden_vectors.txt','rb') as fp: data=fp.read()
print("\n"+"="*60)
print("GOLDEN VECTORS")
print("="*60)
print(f"  файл: golden_vectors.txt, строк: {data.count(chr(10).encode())}")
print(f"  задействовано кодов: {len(np.unique(kg))} из {2*K_MAX+1}")
print(f"  md5: {hashlib.md5(data).hexdigest()}")
print("\nГОТОВО.")
