#!/usr/bin/env python3
"""Netlists for the whole-chip gate simulation (run_caravel_test.sh with GL=1).

  gl_netlists.py <our final netlist, with supplies> <caravel_core.v> <folder with Caravel's RAM netlists> <user_defines.v> <out dir>
Leaves out the cells without a function (fill, decap, tap, antenna diodes): they only cost memory. The other cells
get constant supplies: with nets of 500,000 pins Icarus Verilog doesn't finish compiling (LVS checks the supplies). Gives Caravel's
pads their power-up settings from our user_defines.v, as ChipFoundry does in the layout of the final chip.
Our flip-flops, latches and SRAMs start with random values, as on a real chip (env SEED, default 1), not unknown: the
core's return-address stack has no reset, as a wrong guess of it is corrected, but an unknown one never clears.
"""
import os, random, re, sys

ours, core, rams, defines, out = sys.argv[1:]
IDLE = re.compile(r"^ sky130_(?:fd|ef)_sc_hd__(?:fill|decap|tap|diode)\w* [^;]*; *\n", re.M)

CELL = re.compile(r"^ sky130_fd_sc_hd__\w+ [^;]*; *\n", re.M)
SUPPLY = re.compile(r"\.(VPWR|VPB|VGND|VNB)\((vccd1?|vssd1?|VPWR|VGND)\)")
HIGH = ("VPWR", "VPB")

def constant(m):
    assert (m[1] in HIGH) == (m[2][0].upper() == "V" and m[2][1].lower() in "cp"), m[0]
    return f".{m[1]}(1'b{int(m[1] in HIGH)})"

def strip(path):
    s, n = IDLE.subn("", open(path).read())
    s = CELL.sub(lambda m: SUPPLY.sub(constant, m[0]), s)
    print(f"{path.split('/')[-1]}: {n} cells without a function left out, {len(re.findall(r'^ sky130_', s, re.M))} kept")
    return s

# Plain names for our SRAMs (sram_i, sram_0 ... sram_15), which gates.py fills.
s, n = re.subn(r"\\u_soc\.u_core\.\S*u_(i|d)mem\.\S*g_bank\[(\d+)\]\.u_macro ", lambda m: f"sram_{'i' if m[1] == 'i' else m[2]} ", strip(ours))
assert n == 17, n
# The cells' own models (primitives.v), plus an initial value.
seed = int(os.environ.get("SEED") or 1); rng = random.Random(seed)
s, n = re.subn(r"^ sky130_fd_sc_hd__(dfxtp|dlxtp)_\d+ ", lambda m: f" powerup_{m[1]}_{rng.getrandbits(1)} ", s, flags=re.M)
print(f"user_project_wrapper.v: {n} flip-flops and latches with random values at power-up, seed {seed}")
TABLE = {"dfxtp": ("CLK", "1 (01):?:1; 0 (01):?:0; 1 (x1):1:1; 0 (x1):0:0; 1 (0x):1:1; 0 (0x):0:0; ? (1x):?:-; ? (?0):?:-; * ?:?:-;"),
         "dlxtp": ("GATE", "? 0:?:-; 0 1:?:0; 1 1:?:1; 0 x:0:0; 1 x:1:1;")}
for c, (clk, table) in TABLE.items():
    for v in "01":
        s += f"""primitive powerup_udp_{c}_{v} (Q, D, C);
  output Q; input D, C; reg Q; initial Q = 1'b{v};
  table {table} endtable
endprimitive
module powerup_{c}_{v} (input {clk}, D, VPWR, VGND, VPB, VNB, output Q);
  powerup_udp_{c}_{v} {"`UNIT_DELAY " if c == "dfxtp" else ""}r (Q, D, {clk});
endmodule
"""
open(f"{out}/user_project_wrapper.v", "w").write(s)

for r in ("RAM128", "RAM256"): open(f"{out}/{r}.v", "w").write(strip(f"{rams}/{r}.v"))

d = dict(re.findall(r"`define\s+(\w+)\s+(\S+)", open(defines).read()))
modes = {}
for pin in range(5, 38):
    v = d[f"USER_CONFIG_GPIO_{pin}_INIT"]
    while v.startswith("`"): v = d[v[1:]]
    modes[pin] = int(v.split("h")[1], 16)
s = strip(core)
for pin, v in modes.items():
    s, n = re.subn(rf"\bgpio_defaults_block(?:_\w{{4}})? (gpio_defaults_block_{pin} )", rf"gpio_defaults_set_{v:04x} \1", s)
    assert n == 1, pin
for v in sorted(set(modes.values())):
    s += f"module gpio_defaults_set_{v:04x} (input VGND, input VPWR, output [12:0] gpio_defaults);\n  assign gpio_defaults = 13'h{v:04x};\nendmodule\n"
open(f"{out}/caravel_core.v", "w").write(s)
