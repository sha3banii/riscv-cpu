"""Planted errors for fast_lvs.py:  fast_lvs_test.py layout.spice netlist.pnl.v top [tries per kind, default 12]"""
import copy, random, sys
from fast_lvs import spice, verilog, compare
(a, ap), (b, bp) = spice(sys.argv[1], sys.argv[3]), verilog(sys.argv[2], sys.argv[3])
assert not compare(a, ap, b, bp)[0], 'the original does not match'
rnd = random.Random(1); names = sorted(a); sup = {'VPWR', 'VGND', 'VPB', 'VNB'}
logic = [n for n in names if len(a[n][1].keys() - sup) >= 2]
use = {}
for n in names:
    for p, x in a[n][1].items(): use.setdefault(x, []).append((n, p))
many = sorted(x for x in use if len(use[x]) >= 2 and x not in ('VPWR', 'VGND'))
sig = lambda n: sorted(a[n][1].keys() - sup)
def edit(kind):
    """-> {cell: new entry or None}, ports"""
    n = rnd.choice(logic); t, c = a[n]; c = dict(c)
    if kind == 'macro pins':
        n = rnd.choice([m for m in names if a[m][0].startswith('CF_')]); t, c = a[n]; c = dict(c)
        p, q = rnd.choice([(p, q) for p in c for q in c if p[:2] == q[:2] in ('AD', 'DI', 'DO') and c[p] != c[q]])
        c[p], c[q] = c[q], c[p]; return {n: (t, c)}, ap
    if kind == 'swapped pins':
        while True:
            p, q = rnd.sample(sig(n), 2)
            if c[p] != c[q]: break
            n = rnd.choice(logic); t, c = a[n]; c = dict(c)
        c[p], c[q] = c[q], c[p]; return {n: (t, c)}, ap
    if kind == 'open': x = rnd.choice(many); n, p = rnd.choice(use[x]); return {n: (a[n][0], {**a[n][1], p: 'broken_wire'})}, ap
    if kind == 'short':
        x, y = rnd.sample(many, 2); e = {}
        for n, p in use[x]: e.setdefault(n, (a[n][0], dict(a[n][1])))[1][p] = y
        return e, ap
    if kind == 'wrong size': return {n: (t + '6', c)}, ap
    if kind == 'missing cell': return {rnd.choice(names): None}, ap
    if kind == 'extra cell': return {'extra': a[n]}, ap
    if kind == 'power pin': c['VPWR'] = 'VGND'; return {n: (t, c)}, ap
    if kind == 'floating well': c['VPB'] = 'well'; return {n: (t, c)}, ap
    if kind == 'filler power': n = rnd.choice([m for m in names if m.startswith('FILLER')]); return {n: (a[n][0], {**a[n][1], 'VGND': 'loose'})}, ap
    if kind == 'missing port': return {}, ap - {rnd.choice(sorted(ap))}
bad = 0
for kind in ('swapped pins', 'open', 'short', 'wrong size', 'missing cell', 'extra cell', 'power pin', 'floating well', 'filler power', 'missing port') + (('macro pins',) if any(a[m][0].startswith('CF_') for m in names) else ()):
    k = 0; num = int(sys.argv[4]) if len(sys.argv) > 4 else 12
    for _ in range(num):
        e, ports = edit(kind); m = {**a, **e}; m = {n: v for n, v in m.items() if v}
        k += bool(compare(m, ports, b, bp)[0])
    print(f'{kind:14s} {k}/{num} found'); bad += k != num
# Net names must not matter
ren = {x: f'n{i}' for i, x in enumerate(use) if x not in ap}
print('all inner nets renamed:', 'still passes' if not compare({n: (t, {p: ren.get(x, x) for p, x in c.items()}) for n, (t, c) in a.items()}, ap, b, bp)[0] else 'WRONGLY FAILS')
sys.exit(bool(bad))
