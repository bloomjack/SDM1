import zipfile, numpy as np, sys
fn = sys.argv[1]
z = zipfile.ZipFile(fn)
u = np.frombuffer(z.read('logic-1-1'), dtype='<u2')
bck = ((u >> 14) & 1).astype(np.uint8)
lr  = ((u >> 12) & 1).astype(np.uint8)
din = ((u >> 13) & 1).astype(np.uint8)
er = np.flatnonzero((bck[1:] == 1) & (bck[:-1] == 0)) + 1
el = np.flatnonzero(lr[1:] != lr[:-1]) + 1

rows = []
for i in range(len(el) - 1):
    a, b = el[i], el[i + 1]
    idx = er[(er > a) & (er < b)]
    if len(idx) != 16:
        continue
    bits = [int(din[j]) for j in idx]          # rise 0 = dummy, 1..15 = data
    msb = bits[1]
    v = 0
    for bit in bits[1:]:
        v = (v << 1) | bit
    if msb:
        v -= 1 << 15
    rows.append((int(lr[a]), v, ''.join(map(str, bits))))
print('periods kept:', len(rows), ' first bit pattern:', rows[0][2][:20])
L = np.array([r[1] for r in rows if r[0] == 0], dtype=np.int64)
R = np.array([r[1] for r in rows if r[0] == 1], dtype=np.int64)
for name, w in (('L', L), ('R', R)):
    if len(w) < 8:
        continue
    print('%s n=%d min=%d max=%d pp=%d  first8=%s' % (name, len(w), w.min(), w.max(), w.max() - w.min(), w[:8].tolist()))
