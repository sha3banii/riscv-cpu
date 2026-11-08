#!/usr/bin/env python3
"""Compare core_pipelined's architectural trace with Sail's.

  compare_traces.py <sail_trace> <core_reg_trace> <core_store_trace>

Sail trace (from --trace-instr --trace-gpr --trace-mem) is reduced to two
program-order streams -- register writes "xN value" and stores "addr size
value" (size from the sb/sh/sw mnemonic, value masked to it) -- and
each is compared with the core's. Exit 0 if both match exactly, else
report the first divergence with Sail's instruction for context.
"""
import re
import sys

sail_path, core_reg_path, core_store_path = sys.argv[1:4]
instr_re = re.compile(r"^\[(\d+)\] \[\w+\]: 0x([0-9A-Fa-f]+) \(0x([0-9A-Fa-f]+)\) (.*?)\s*$")
reg_re = re.compile(r"^x(\d+) <- 0x([0-9A-Fa-f]+)")
memw_re = re.compile(r"^mem\[W,0x([0-9A-Fa-f]+)\] <- 0x([0-9A-Fa-f]+)")
SIZES = {"sb": 1, "sh": 2, "sw": 4}

sail_regs, sail_stores = [], []      # (key, context)
ctx, mnem = "", ""
with open(sail_path) as f:
    for line in f:
        m = instr_re.match(line)
        if m:
            ctx = f"insn #{m.group(1)} pc=0x{int(m.group(2), 16):08x} {m.group(4).split('  ')[0]}"
            mnem = m.group(4).split()[0]
            continue
        m = reg_re.match(line)
        if m:
            rd = int(m.group(1))
            if rd != 0:
                sail_regs.append((f"x{rd} {int(m.group(2), 16) & 0xFFFFFFFF:08x}", ctx))
            continue
        m = memw_re.match(line)
        if m:
            size = SIZES.get(mnem, 4)
            val = int(m.group(2), 16) & ((1 << (8 * size)) - 1)
            sail_stores.append((f"{int(m.group(1), 16) & 0xFFFFFFFF:08x} {size} {val:08x}", ctx))

def load(path):
    with open(path) as f:
        return [l.strip() for l in f if l.strip()]

ok = True
for name, sail, core in (("register writes", sail_regs, load(core_reg_path)),
                         ("stores", sail_stores, load(core_store_path))):
    n = min(len(sail), len(core))
    bad = next((i for i in range(n) if sail[i][0] != core[i]), None)
    if bad is None and len(sail) == len(core):
        print(f"{name}: {len(core)} match exactly")
        continue
    ok = False
    if bad is None:
        print(f"{name}: first {n} match, then lengths differ (Sail {len(sail)}, core {len(core)})")
        bad = n
        if bad < len(sail):
            print(f"  next Sail entry: {sail[bad][0]}  ({sail[bad][1]})")
        if bad < len(core):
            print(f"  next core entry: {core[bad]}")
    else:
        print(f"{name}: DIVERGE at entry {bad} of {n}")
        print(f"  Sail: {sail[bad][0]}  ({sail[bad][1]})")
        print(f"  core: {core[bad]}")
        for j in range(max(0, bad - 3), bad):
            print(f"  (ok before: {sail[j][0]}  {sail[j][1]})")
sys.exit(0 if ok else 1)
