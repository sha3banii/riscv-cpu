#!/usr/bin/env python3
"""Write sail_coremark.json: Sail's default RV32 configuration with this
project's memory map, for golden-model co-simulation.

Our programs are linked with code at 0x0 and data at 0x80000, and the
CoreMark port writes its result/halt words to 0xFFC0-0xFFF8. Sail's
default map has a ROM at 0x1000 (overlapping our code) and RAM only at
0x80000000. This keeps Sail's device region and high RAM (no overlap),
drops the ROM, and adds two RAM regions with Sail's own RAM attributes:
0x0-0x3FFFF (code + result words; executable and writable) and
0x80000-0x8FFFF (data).

Usage: make_sail_config.py <sail_riscv_sim> <out.json>
"""
import copy, json, re, subprocess, sys

sim, out = sys.argv[1], sys.argv[2]
text = subprocess.run([sim, "--rv32", "--print-default-config"],
                      capture_output=True, text=True, check=True).stdout
text = re.sub(r"^\s*//.*$", "", text, flags=re.M)       # full-line comments
text = re.sub(r",(\s*[}\]])", r"\1", text)              # trailing commas
cfg = json.loads(text)

regions = cfg["memory"]["regions"]
ram = next(r for r in regions if r["attributes"]["mem_type"] == "MainMemory")
kept = [r for r in regions if int(r["base"]["value"], 16) >= 0x2000000]

def region(base, size):
    r = copy.deepcopy(ram)
    r["base"]["value"] = hex(base)
    r["size"]["value"] = hex(size)
    return r

cfg["memory"]["regions"] = [region(0x0, 0x40000), region(0x80000, 0x10000)] + kept
json.dump(cfg, open(out, "w"), indent=1)
print(f"{out}: regions", [(r["base"]["value"], r["size"]["value"]) for r in cfg["memory"]["regions"]])
