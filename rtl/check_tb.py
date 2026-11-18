# Bit-exact check: TB dump (addr, j3_out) vs reference ROM model
import json
ref = json.load(open('sine_rom_ref.json'))
lines = open('tb_out.txt').read().split()
rows = [(int(lines[2*i]), int(lines[2*i+1])) for i in range(len(lines)//2)]
mismatch = 0
for addr, j3 in rows:
    v = ref[addr]           # 18-bit signed decimal
    s24 = (v << 6) & 0xFFFFFF
    if s24 & (1 << 23):     # negative in 24-bit
        signed = s24 - (1 << 24)
    else:
        signed = s24
    exp8 = (signed >> 16) & 0xFF
    if j3 != exp8:
        mismatch += 1
        if mismatch < 5:
            print('MISMATCH addr', addr, 'j3', j3, 'exp', exp8)
print('rows checked:', len(rows), 'mismatches:', mismatch)
print('PASS' if mismatch == 0 else 'FAIL')
