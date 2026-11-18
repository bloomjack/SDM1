import re
src = open('interp_coeffs.v', encoding='utf-8', errors='replace').read()
m = re.search(r'module coef_rom_6\b.*?endmodule', src, re.S)
txt = m.group(0)
coefs = {}
for a, v in re.findall(r"6'd(\d+)\)?:?\s*data\s*=\s*(-?\d+)", txt):
    coefs[int(a)] = int(v)
if not coefs:
    for a, v in re.findall(r"(\d+)'d(\d+):\s*data = (-?\d+)", txt):
        pass
print('coef_rom_6:', coefs)
with open('coef6.txt', 'w') as f:
    for a in sorted(coefs):
        f.write('%d %d\n' % (a, coefs[a]))
