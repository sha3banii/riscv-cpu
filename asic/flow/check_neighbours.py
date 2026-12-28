#!/usr/bin/env python3
"""Cells side by side that break npc.2 (npc_neighbours.txt), from a DEF, in seconds:
    check_neighbours.py <def> <merged LEF of the cells>"""
import re, sys
from pathlib import Path
P = "sky130_fd_sc_hd__"
bad = set()
for l in open(Path(__file__).with_name("npc_neighbours.txt")):
    if l[0] != "#":
        a, x, b, y = l.split(); bad |= {((a, x), (b, y)), ((b, y), (a, x))}
width = {m[1]: round(float(m[2]) * 1000) for m in re.finditer(r"^MACRO (\S+)\n(?:(?!^MACRO).*\n)*?\s*SIZE\s+([\d.]+)\s+BY", open(sys.argv[2]).read(), re.M)}
s = open(sys.argv[1]).read(); s = s[s.index("\nCOMPONENTS"):s.index("END COMPONENTS")]
rows = {}
for m in re.finditer(r"- (\S+) (sky130\S+).*? \( (\d+) (\d+) \) (\w+)", s):
    rows.setdefault(int(m[4]), []).append((int(m[3]), int(m[3]) + width.get(m[2], 0), m[1], m[2], m[5]))
n = 0
edge = lambda c, right: (c[3].replace(P, ""), "lr"[right != (c[4] in ("FN", "S"))])
for y, r in rows.items():
    r.sort()
    for a, b in zip(r, r[1:]):
        if a[1] == b[0] and (edge(a, True), edge(b, False)) in bad:
            n += 1; print(f"{a[2]} ({a[3]} {a[4]}) | {b[2]} ({b[3]} {b[4]}) at {b[0] / 1000} {y / 1000}")
print(n, "bad neighbours"); sys.exit(n > 0)
