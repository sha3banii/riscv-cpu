"""Plans a shallow clock tree (used by clock_tree.tcl).

TritonCTS treats a clock gate as a sink and hangs a new tree behind it: on this chip,
with hundreds of gates, 10 to 14 buffer levels and arrivals 5ns apart. Here every
register group gets one last driver, a buffer or a copy of its clock gate, and all of
them sit at the same depth below a common upper tree.

    clock_tree.py <in> <liberty> <out>
    clock_tree.py trim <out> <liberty> <measured> <swaps>

in, by clock_tree.tcl, positions in um, capacitances in fF:
    param <name> <value>
    root <net> <x> <y>
    gate <instance> <net of its clock> <net of its output>
    sink <net> <instance> <pin> <x> <y> <cap> <wanted extra delay, ns>
out: node <id> <cell> <x> <y> <parent id, or - for the root net> <gate copied, or ->
     sink <node id> <instance> <pin>
     size <node id> <load> <depth above the registers, 1 = last driver> <parent> <extra delay>
measured: <node id> <arrival at its output, ns>, for the last drivers
swaps: <node id> <cell>
"""
import bisect, math, re, sys, collections

P = {"wire_cap": 0.184, "leaf_cap": 110.0, "leaf_span": 300.0, "node_cap": 240.0,
     "trunk_step": 550.0, "leaf_delay": 0.0, "class_step": 0.25, "sram_early": 0.0, "top_nodes": 12}


# ---- The library's delay tables ---------------------------------------------
class Cell:
    def __init__(self, text, inp, out):
        self.cap = 0.0
        pins = re.split(r'\n\s*pin \(', text)[1:]
        for p in pins:
            name = p.split(")")[0].strip('"')
            if name == inp:
                self.cap = float(re.search(r'\bcapacitance : ([\d.]+)', p)[1]) * 1000
            if name == out:
                self.max = float(re.search(r'max_capacitance : ([\d.]+)', p)[1]) * 1000
                for t in re.split(r'\n\s*timing \(', p)[1:]:
                    if not re.search(r'related_pin : "%s"' % inp, t) or "cell_rise" not in t:
                        continue
                    self.d, self.s = self.table(t, "cell_rise"), self.table(t, "rise_transition")
                    break

    @staticmethod
    def table(t, name):
        b = re.search(name + r' ?\([^)]*\) \{(.*?\);)\s*\}', t, re.S)[1]
        nums = lambda s: [float(x) for x in re.findall(r'[-\d.e]+', s)]
        i1 = nums(re.search(r'index_1 ?\((.*?)\)', b, re.S)[1])
        i2 = nums(re.search(r'index_2 ?\((.*?)\)', b, re.S)[1])
        v = nums(re.search(r'values ?\((.*?)\);', b, re.S)[1])
        return i1, i2, [v[k * len(i2):(k + 1) * len(i2)] for k in range(len(i1))]

    @staticmethod
    def look(tab, slew, load):
        i1, i2, v = tab; load /= 1000
        a = min(max(bisect.bisect(i1, slew) - 1, 0), len(i1) - 2)
        b = min(max(bisect.bisect(i2, load) - 1, 0), len(i2) - 2)
        x = (slew - i1[a]) / (i1[a + 1] - i1[a]); y = (load - i2[b]) / (i2[b + 1] - i2[b])
        return (v[a][b] * (1 - x) + v[a + 1][b] * x) * (1 - y) + (v[a][b + 1] * (1 - x) + v[a + 1][b + 1] * x) * y

    def delay(self, slew, load): return self.look(self.d, slew, load)
    def slew(self, slew, load): return self.look(self.s, slew, load)


def read_cells(lib):
    text = open(lib).read(); out = {}
    for c in re.split(r'\n\s*cell \(', text)[1:]:
        n = c.split(")")[0].strip('"')
        if re.fullmatch(r'sky130_fd_sc_hd__(clkbuf_(2|4|8|16)|clkdlybuf4s(15|18|25|50)_[12]|dlclkp_[124])', n):
            g = "dlclkp" in n
            out[n[17:]] = Cell(c, "CLK" if g else "A", "GCLK" if g else "X")
    return out


# ---- Geometry ----------------------------------------------------------------
def wire(pts):
    """Length of a rectilinear spanning tree, less the 8% a Steiner tree saves."""
    if len(pts) < 2: return 0.0
    left = list(pts[1:]); d = [abs(p[0] - pts[0][0]) + abs(p[1] - pts[0][1]) for p in left]; tot = 0.0
    while left:
        k = min(range(len(left)), key=d.__getitem__); tot += d[k]; q = left.pop(k); d.pop(k)
        for i, p in enumerate(left):
            e = abs(p[0] - q[0]) + abs(p[1] - q[1])
            if e < d[i]: d[i] = e
    return tot * 0.92


def mid(v):
    v = sorted(v); return (v[(len(v) - 1) // 2] + v[len(v) // 2]) / 2


def load(items):
    c = (mid([i.x for i in items]), mid([i.y for i in items]))
    return sum(i.cap for i in items) + P["wire_cap"] * wire([c] + [(i.x, i.y) for i in items])


def split(items, cap, span):
    """Halves the group along its longer side until each part is light and small enough."""
    xs, ys = [i.x for i in items], [i.y for i in items]
    w, h = max(xs) - min(xs), max(ys) - min(ys)
    if len(items) == 1 or (w + h <= span and sum(i.cap for i in items) < cap and load(items) <= cap): return [items]
    items = sorted(items, key=(lambda i: (i.x, i.y)) if w > h else (lambda i: (i.y, i.x)))
    est = sum(i.cap for i in items) + (load(items) - sum(i.cap for i in items) if len(items) < 400 else 1e9)
    k = 2 if est < 2 * cap or len(items) > 60 else 3 if est < 3 * cap else 2
    n = len(items); parts = [items[n * j // k:n * (j + 1) // k] for j in range(k)]
    return [q for p in parts if p for q in split(p, cap, span)]


def merge(groups, cap, span):
    """Joins small neighbouring groups while the result stays within the limits."""
    done = False
    while not done:
        done = True; groups.sort(key=load)
        for a in groups:
            ax, ay = mid([i.x for i in a]), mid([i.y for i in a]); best = None
            for b in groups:
                if b is a: continue
                if abs(mid([i.x for i in b]) - ax) + abs(mid([i.y for i in b]) - ay) > span: continue
                j = a + b
                if max(i.x for i in j) - min(i.x for i in j) + max(i.y for i in j) - min(i.y for i in j) > span: continue
                l = load(j)
                if l <= cap and (best is None or l < best[0]): best = (l, b)
            if best:
                b = best[1]; groups = [g for g in groups if g is not a and g is not b] + [a + b]; done = False; break
    return groups


class Item:
    def __init__(self, x, y, cap, ref): self.x, self.y, self.cap, self.ref = x, y, cap, ref


class Node:
    def __init__(self, kids, gate=None):
        self.kids, self.gate, self.cell, self.series = kids, gate, None, []
        self.x, self.y = mid([k.x for k in kids]), mid([k.y for k in kids]); self.load = load(kids)
        self.below = 0.0        # delay from this node's input to the registers


def main(fin, lib, fout):
    cells = read_cells(lib); sinks = collections.defaultdict(list); gate_of = {}; root = None
    for l in open(fin):
        f = l.split()
        if f[0] == "param": P[f[1]] = float(f[2])
        elif f[0] == "root": root = (f[1], float(f[2]), float(f[3]))
        elif f[0] == "gate": gate_of[f[3]] = (f[1], f[2])
        elif f[0] == "sink": sinks[f[1]].append((Item(float(f[4]), float(f[5]), float(f[6]), (f[2], f[3])), float(f[7])))
    SL = 0.25                                  # a typical input slew
    leaves = []
    for net, s in sinks.items():
        if net != root[0] and gate_of[net][1] != root[0]: sys.exit(f"{net}: a gate behind a gate")
        cls = collections.defaultdict(list)
        for i, extra in s: cls[i.ref[1] == "CLKin", round(extra / P["class_step"])].append(i)
        for (sram, c), items in cls.items():
            if sram: gs = [[i] for i in items]
            else: gs = merge(split(items, P["leaf_cap"], P["leaf_span"]), P["leaf_cap"], P["leaf_span"])
            for g in gs:
                n = Node(g, None if net == root[0] else gate_of[net][0]); n.extra = c * P["class_step"]
                n.sram = sram; leaves.append(n)
    # Each leaf's driver: the size whose delay is nearest the target (the median of the
    # middle size), plus a delay cell where registers want their clock later.
    kind = lambda n, k: ("dlclkp_%d" if n.gate else "clkbuf_%d") % k
    d = lambda n, c: cells[c].delay(SL, n.load)
    goal = P["leaf_delay"] or mid([d(n, kind(n, 2 if n.gate else 4)) for n in leaves])
    for n in leaves:
        size = (1, 2, 4) if n.gate else (2, 4, 8, 16)
        ok = [k for k in size if n.load < 0.75 * cells[kind(n, k)].max and cells[kind(n, k)].slew(SL, n.load) < 0.75] or [size[-1]]
        g = goal - (P["sram_early"] if n.sram and not n.extra else 0)
        k = min(ok, key=lambda k: abs(d(n, kind(n, k)) - g)); n.cell = kind(n, k); n.below = d(n, n.cell); n.cap = cells[n.cell].cap
        if n.extra > 0:
            short = goal + n.extra - n.below; cand = [(abs(short), [])]
            for c in cells:
                if "dlclkp" in c: continue
                one = cells[c].delay(SL, n.cap + 4); cand.append((abs(short - one), [c])); cand.append((abs(short - 2 * one), [c, c]))
            n.series = min(cand, key=lambda t: (round(t[0], 2), len(t[1])))[1]
            for c in n.series: n.below += cells[c].delay(SL, n.cap + 4); n.cap = cells[c].cap
    level, depth = leaves, 1
    while len(level) > P["top_nodes"]:
        gs = merge(split(level, P["node_cap"], 1e9), P["node_cap"], 1e9)
        nodes = [Node(g) for g in gs]
        want = [max(k.below for k in n.kids) for n in nodes]; low = min(want)
        mean = [sum(k.below for k in n.kids) / len(n.kids) for n in nodes]; m = mid(mean); base = mid([d(n, "clkbuf_8") for n in nodes])
        for n, a in zip(nodes, mean):
            ok = [k for k in (4, 8, 16) if n.load < 0.7 * cells["clkbuf_%d" % k].max and cells["clkbuf_%d" % k].slew(SL, n.load) < 0.6] or [16]
            k = min(ok, key=lambda k: abs(d(n, "clkbuf_%d" % k) + a - m - base)); n.cell = "clkbuf_%d" % k
            n.below = a + d(n, n.cell); n.cap = cells[n.cell].cap; n.extra = 0
        level = nodes; depth += 1
        print(f"level {depth}: {len(nodes)} nodes, load {min(n.load for n in nodes):.0f} to {max(n.load for n in nodes):.0f}fF, delay below {min(n.below for n in nodes):.2f} to {max(n.below for n in nodes):.2f}ns")
    out = open(fout, "w"); ids = 0
    def put(cell, x, y, parent, gate="-"):
        nonlocal ids
        ids += 1; out.write(f"node {ids} sky130_fd_sc_hd__{cell} {x:.3f} {y:.3f} {parent} {gate}\n"); return ids
    # The middle of the chip drives these last nodes, each over the same number of
    # repeaters, evenly spaced; the sizes make up for the different lengths.
    top = Node(level); top.cell = "clkbuf_16"
    far = max(abs(n.x - top.x) + abs(n.y - top.y) for n in level); reps = max(1, math.ceil(far / P["trunk_step"]))
    chain = lambda n, k: reps * cells["clkbuf_%d" % k].delay(SL, 5 + P["wire_cap"] * (abs(n.x - top.x) + abs(n.y - top.y)) / reps) + n.below
    slow = max(chain(n, 16) for n in level)
    for n in level: n.rep = min((8, 16), key=lambda k: abs(chain(n, k) - slow))
    print(f"middle: {len(level)} branches of {reps} repeaters, delay below {min(chain(n, n.rep) for n in level):.2f} to {max(chain(n, n.rep) for n in level):.2f}ns")
    steps = int((abs(top.x - root[1]) + abs(top.y - root[2])) / P["trunk_step"]); par = "-"
    for k in range(steps):                    # from the port to the middle, equally spaced
        t = (k + 0.1) / steps; par = put("clkbuf_16", root[1] + t * (top.x - root[1]), root[2] + t * (top.y - root[2]), par)
    def deep(n): return 1 + (deep(n.kids[0]) if isinstance(n.kids[0], Node) else 0)
    def walk(n, par):
        for c in reversed(n.series): par = put(c, n.x, n.y, par)
        me = put(n.cell, n.x, n.y, par, n.gate or "-")
        if n is not top: out.write(f"size {me} {n.load:.1f} {deep(n)} {par} {n.extra:.2f}\n")
        for k in n.kids:
            if isinstance(k, Node):
                p = me
                for j in range(reps if n is top else 0):
                    t = (j + 0.2) / reps; p = put("clkbuf_%d" % k.rep, top.x + t * (k.x - top.x), top.y + t * (k.y - top.y), p)
                    seg = (abs(k.x - top.x) + abs(k.y - top.y)) / reps * (1 if j < reps - 1 else 0.8)
                    out.write(f"size {p} {5 + P['wire_cap'] * seg:.1f} 99 - 0\n")
                walk(k, p)
            else: out.write(f"sink {me} {k.ref[0]} {k.ref[1]}\n")
    walk(top, par); out.close()
    c = collections.Counter(n.cell for n in leaves)
    print(f"{len(leaves)} last drivers ({sum(1 for n in leaves if n.gate)} gates from {len(gate_of)}), {ids} cells, depth {depth}+{reps}+1+{steps}; {dict(c)}")
    tot = sum(n.load for n in leaves); pins = sum(k.cap for n in leaves for k in n.kids)
    print(f"load at the registers {tot / 1000:.1f}pF, of it {pins / 1000:.1f}pF pins")
    print(f"last drivers: load median {mid([n.load for n in leaves]):.0f}fF, delay {min(n.below for n in leaves):.2f} to {max(n.below for n in leaves):.2f}ns, target {goal:.2f}ns")


def trim(plan, lib, measured, fout):
    """Other driver sizes that bring the measured arrivals together, from the middle
    of the tree outwards: each driver by the mean error of what it drives."""
    cells = read_cells(lib); SL = 0.25; cell, up, node = {}, {}, {}
    for l in open(plan):
        f = l.split()
        if f[0] == "node": cell[f[1]] = f[2][17:]; up[f[1]] = f[5]
        elif f[0] == "size": node[f[1]] = (float(f[2]), int(f[3]), float(f[5]))
    at = {l.split()[0]: float(l.split()[1]) for l in open(measured)}
    goal = mid([a for n, a in at.items() if node[n][2] == 0]); err = {n: a - goal - node[n][2] for n, a in at.items()}
    before = sorted(err.values()); swaps = {}
    def pick(n, e):
        load = node[n][0]; kind, now = cell[n].rsplit("_", 1); d = lambda k: cells[f"{kind}_{k}"].delay(SL, load)
        ok = [k for k in ((1, 2, 4) if kind == "dlclkp" else (2, 4, 8, 16)) if load < 0.75 * cells[f"{kind}_{k}"].max
              and cells[f"{kind}_{k}"].slew(SL, load) < 0.75] or [int(now)]
        k = min(ok + [int(now)], key=lambda k: (round(abs(d(k) - d(int(now)) + e), 2), k != int(now)))
        if k != int(now): swaps[n] = f"{kind}_{k}"
        return d(k) - d(int(now))
    below = collections.defaultdict(list)
    for n in at:
        q = n
        while q != "-": below[q].append(n); q = up[q]
    for q in sorted(below, key=int):           # numbered from the middle outwards
        if q not in node: continue             # the trunk, the middle and delay cells
        c = pick(q, sum(err[n] for n in below[q]) / len(below[q]))
        for n in below[q]: err[n] += c
    after = sorted(err.values()); k = len(after) // 20
    with open(fout, "w") as f:
        for n, c in swaps.items(): f.write(f"{n} sky130_fd_sc_hd__{c}\n")
    print(f"trim: {len(swaps)} drivers changed; 90% within {before[k]:.2f} to {before[-k-1]:.2f}ns, expected {after[k]:.2f} to {after[-k-1]:.2f}ns")


if __name__ == "__main__":
    sys.setrecursionlimit(10000); trim(*sys.argv[2:6]) if sys.argv[1] == "trim" else main(*sys.argv[1:4])
