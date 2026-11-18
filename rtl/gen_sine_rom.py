# Generates sine ROM for test_gen NCO + numpy reference
# Output: sine_rom_lut.v — standalone module (combinational case), 1024 pts x 18 bits
import math, json, os

N = 1024          # full-cycle points
W = 18            # bits signed
AMP = (1 << (W-1)) - 1   # 131071

vals = [round(math.sin(2*math.pi*i/N) * AMP) for i in range(N)]
assert all(-(1<<(W-1)) <= v <= AMP for v in vals)

out = 'D:\\Gowin\\Gowin_V1.9.12.04_x64\\IDE\\data\\examples\\primer25k_sdm\\rtl\\sine_rom_lut.v'
os.makedirs(os.path.dirname(out), exist_ok=True)

with open(out, 'w') as f:
    f.write("// sine_rom_lut.v - generated full-cycle sine ROM (1024 x 18 bits)\n")
    f.write("// value(i) = round(sin(2*pi*i/%d) * %d)\n" % (N, AMP))
    f.write("module sine_rom_lut (\n")
    f.write("    input  wire [9:0]  addr,\n")
    f.write("    output reg  [17:0] data\n")
    f.write(");\n")
    f.write("always @(*) begin\n")
    f.write("    case (addr)\n")
    for i, v in enumerate(vals):
        f.write("        10'h%03X: data = 18'h%05X;\n" % (i, v & 0x3FFFF))
    f.write("        default: data = 18'h00000;\n")
    f.write("    endcase\n")
    f.write("end\n")
    f.write("endmodule\n")
print("rom written:", out)

with open('D:\\Gowin\\Gowin_V1.9.12.04_x64\\IDE\\data\\examples\\primer25k_sdm\\rtl\\sine_rom_ref.json', 'w') as f:
    json.dump(vals, f)
print("reference json written")
