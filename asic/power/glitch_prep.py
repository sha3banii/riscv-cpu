"""Netlist, delays and recorded activity -> one plain file for glitch_sim.cpp.
    glitch_prep.py <sim.v> <sdf> <cells .lib> <vcd> <scope depth module> <out>"""
import re, sys
from collections import defaultdict
nl, sdf, lib, vcd, scope, out = sys.argv[1:7]

# ---- Cell functions and the sense of each arc, from the liberty file
used = set(re.findall(r'^ *(sky130_fd_sc_hd__\w+) ', open(nl).read(), re.M))
cells, text = {}, open(lib).read()
for blk in re.split(r'\n\s*cell \("', text)[1:]:
    name = blk[:blk.index('"')]
    if name not in used: continue
    ins, fn, sense, pin, rel = [], {}, defaultdict(list), None, None
    for m in re.finditer(r'\bpin \("(\w+)"\)|direction : "(\w+)"|related_pin : "(\w+)"|timing_sense : "(\w+)"|\bfunction : "([^"]*)"', blk):
        if m[1]: pin = m[1]
        elif m[2] == 'input': ins.append(pin)
        elif m[3]: rel = m[3]
        elif m[4]: sense[rel, pin].append(m[4][0])
        elif m[5] and pin not in ('VGND', 'VNB', 'VPB', 'VPWR'): fn[pin] = m[5]
    cells[name] = (ins, fn, sense)

def table(ins, f):
    e = re.sub(r'!\s*(\w+)', r'(1-\1)', f)
    while '!' in e: e = re.sub(r'!\(([^()]*)\)', r'(1-(\1))', e, count=1)
    code = compile(e, f, 'eval'); t = 0
    for i in range(1 << len(ins)):
        if eval(code, {}, {p: i >> k & 1 for k, p in enumerate(ins)}): t |= 1 << i
    return t

# ---- Delays in ps: cell arcs and wires
arcs, wires, inst = defaultdict(list), {}, ''
num = r'\((?:([\d.-]+)?::([\d.-]+)?)?\)'
iop, wir = re.compile(r'\(IOPATH (\S+) (\S+) ' + num + r'(?: ' + num + ')?'), re.compile(r'\(INTERCONNECT (\S+) (\S+) ' + num + r'(?: ' + num + ')?')
ps = lambda x: round(1000 * float(x or 0))
for l in open(sdf):
    if 'IOPATH' in l:
        m = iop.search(l); r = ps(m[4]); arcs[inst, m[1], m[2]].append((r, ps(m[6]) if m[6] else r))
    elif 'INTERCONNECT' in l:
        m = wir.search(l); r = ps(m[4]); wires[m[2].replace('\\', '')] = (r, ps(m[6]) if m[6] else r)
    elif '(INSTANCE' in l: inst = l.split('(INSTANCE')[1].strip()[:-1].replace('\\', '')

# ---- Nets, instances
net, sinks = {}, defaultdict(list)
def N(s):
    s = s.strip()
    s = s[1:].strip() if s.startswith('\\') else s
    return net.setdefault(s, len(net))
src = open(nl).read(); body = src[src.index(';') + 1:]
alias = [(N(a), N(b)) for a, b in re.findall(r'^ assign (.*?) = (.*?);', body, re.M)]
G, special = [], []             # gates: kind, table, output, [(input net, wire r, f, [(r, f) by output for each sense])]
WIDTH = {'AD': 10, 'BEN': 32, 'DI': 32, 'DO': 32}
conn = re.compile(r'\.(\w+)\s*\((.*?)\)(?=\s*(?:,|\Z))', re.S)
for m in re.finditer(r'^ (sky130_fd_sc_hd__\w+|CF_SRAM_1024x32) (\\\S+ |\w+)\s*\((.*?)\);', body, re.S | re.M):
    cell, name = m[1], m[2].strip().lstrip('\\'); c = {p: x for p, x in conn.findall(m[3])}
    W = lambda p: wires.get(f'{name}/{p}', (0, 0))
    if cell.startswith('CF_'):
        q = [x for x in c['DO'].strip().strip('{}').split(',')]; ck = N(c['CLKin'])
        if len(q) == 1 and '[' not in q[0]: q = [f'{q[0].strip()}[{i}]' for i in range(31, -1, -1)]
        for i, x in enumerate(reversed(q)):
            a = arcs[name, 'CLKin', f'DO[{i}]']; d = (max(v[0] for v in a), max(v[1] for v in a))
            G.append(('F', 0, N(x), [(ck, *W('CLKin'), [d, d])]))
        continue
    ins, fn, sense = cells[cell]; base = cell[17:]
    if base.startswith('conb'): continue
    if base.startswith('df'):
        for q in ('Q', 'Q_N'):
            if c.get(q, '').strip(): a = arcs[name, 'CLK', q][0]; G.append(('F', 0, N(c[q]), [(N(c['CLK']), *W('CLK'), [a, a])]))
        continue
    if base.startswith('dlxtp') or base.startswith('dlclkp'):
        k, e, d, q = ('L', 'GATE', 'D', 'Q') if base.startswith('dlx') else ('G', 'CLK', 'GATE', 'GCLK')
        if not c.get(q, '').strip(): continue
        a = arcs[name, e, q][0]; b = (arcs.get((name, d, q)) or [a])[0]
        G.append((k, 0, N(c[q]), [(N(c[e]), *W(e), [a, a]), (N(c[d]), *W(d), [b, b])])); continue
    for o, f in fn.items():
        if not c.get(o, '').strip(): continue
        use = [p for p in ins if re.search(rf'\b{p}\b', f)]; L = []
        for p in use:
            a = arcs.get((name, p, o)) or [(0, 0)]
            s = sense[p, o][::-1]                      # OpenSTA writes the arcs of a pin in reverse order
            pos = [v for v, t in zip(a, s) if t != 'n'] if len(a) > 1 and len(a) == len(s) else a
            neg = [v for v, t in zip(a, s) if t != 'p'] if len(a) > 1 and len(a) == len(s) else a
            mx = lambda z: (max(v[0] for v in z), max(v[1] for v in z))
            L.append((N(c[p]), *W(p), [mx(pos or a), mx(neg or a)]))
        G.append(('C', table(use, f), N(c[o]), L))

# ---- Names in the recording
ids, depth, on = defaultdict(list), [], False
with open(vcd) as f:
    for l in f:
        w = l.split()
        if not w: continue
        if w[0] == '$scope': depth.append(w[2]); on = '/'.join(depth) == scope
        elif w[0] == '$upscope': depth.pop(); on = '/'.join(depth) == scope
        elif w[0] == '$var' and on:
            nm, wd = w[4], int(w[2])
            if len(w) > 6 and w[5].startswith('['):
                hi = int(re.match(r'\[(\d+)', w[5])[1])
                for i in range(wd):
                    if f'{nm}[{hi - i}]' in net: ids[w[3]].append((i, wd, net[f'{nm}[{hi - i}]']))
            elif nm in net: ids[w[3]].append((0, 1, net[nm]))
        elif w[0] == '$enddefinitions': break
seen = {n for v in ids.values() for _, _, n in v}
drv = {g[2] for g in G}
missing = [n for n, i in net.items() if i not in seen and i in drv]
print(f'{len(net)} nets, {len(G)} gate outputs, {len(missing)} driven nets not recorded', missing[:5], file=sys.stderr)
with open(out, 'w') as f:
    f.write(f'{len(net)} {len(G)} {len(ids)} {len(alias)}\n')
    for n in net: f.write(n + '\n')
    for a in alias: f.write('%d %d\n' % a)
    for k, t, o, L in G:
        f.write(f'{k} {t} {o} {len(L)} ' + ' '.join(f'{n} {r} {fa} {p[0]} {p[1]} {q[0]} {q[1]}' for n, r, fa, (p, q) in L) + '\n')
    for i, v in ids.items(): f.write(f'{i} {len(v)} ' + ' '.join(f'{a} {b} {c}' for a, b, c in v) + '\n')
