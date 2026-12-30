"""Part of straighten.sh: short ways for detoured nets, written as "guide" edits.

Works on the router's guide grid (6.9um). Every net grows as a tree, from its first pin to
the nearest pin still missing, by the cheapest way: length, plus corners, plus a
charge for crowded places; macros are closed. New ways count as crowding for the next net.
"""
import sys, os, re, heapq, collections
w, out = sys.argv[1:]; G = 6900; MIN = float(os.environ.get('MIN', 250)); RATIO = float(os.environ.get('RATIO', 1.6))
skip = set(os.environ.get('SKIP', '').split()); CAP = (26, 20)      # tracks per grid cell: across, up
use = (collections.Counter(), collections.Counter())
for l in open(w + '/guides.txt'):
    m, *b = l.split(); d = {'met1': 0, 'met3': 0, 'met5': 0, 'met2': 1, 'met4': 1}.get(m)
    if d is None: continue
    x0, y0, x1, y1 = (int(v) // G for v in b)
    for x in range(x0, max(x1, x0 + 1)):
        for y in range(y0, max(y1, y0 + 1)): use[d][x, y] += 1
macros = [tuple(map(int, l.split())) for l in open(w + '/macros.txt')]
shut = set()
for x0, y0, x1, y1 in macros:
    for x in range((x0 - 1000) // G, (x1 + 1000) // G + 1):
        for y in range((y0 - 1000) // G, (y1 + 1000) // G + 1): shut.add((x, y))
XM, YM = 2920000 // G, 3520000 // G
def cost(d, c): return 1 + 6 * max(0, use[d][c] / CAP[d] - 0.6)
def door(x, y):
    """way from a macro's pin to the open: cells straight out of the nearest edge"""
    c = (x // G, y // G); r = [c]
    if c not in shut: return r
    m = min(macros, key=lambda m: max(m[0] - x, x - m[2], 0) + max(m[1] - y, y - m[3], 0))
    dx, dy = min(((x - m[0], (-1, 0)), (m[2] - x, (1, 0)), (y - m[1], (0, -1)), (m[3] - y, (0, 1))))[1]
    while r[-1] in shut:
        r.append((r[-1][0] + dx, r[-1][1] + dy))
        if len(r) > 6: return None
    return r
def way(tree, goals):
    q = [(0, c, None, None) for c in tree]; heapq.heapify(q); seen = {}
    gx0 = min(c[0] for c in goals | tree) - 40; gx1 = max(c[0] for c in goals | tree) + 40
    gy0 = min(c[1] for c in goals | tree) - 40; gy1 = max(c[1] for c in goals | tree) + 40
    while q:
        k, c, d, prev = heapq.heappop(q)
        if (c, d) in seen: continue
        seen[c, d] = prev
        if c in goals:
            r = []; s = (c, d)
            while s: r.append(s[0]); s = seen[s]
            return r
        for nd, dx, dy in ((0, 1, 0), (0, -1, 0), (1, 0, 1), (1, 0, -1)):
            n = (c[0] + dx, c[1] + dy)
            if n in shut or not (max(0, gx0) <= n[0] <= min(XM, gx1) and max(0, gy0) <= n[1] <= min(YM, gy1)) or (n, nd) in seen: continue
            heapq.heappush(q, (k + cost(nd, n) + (3 if d is not None and nd != d else 0), n, nd, (c, d)))
jobs = []
for l in open(w + '/nets.txt'):
    n, pin, m, length, hp, *p = l.split(); length, hp = int(length) / 1000, int(hp) / 1000; p = list(map(int, p))
    if re.search(r'clktree|clkport|clklate|/GCLK$', n + ' ' + pin) or re.search('dlclk|clkdlybuf', m) or n in skip: continue
    if len(p) // 2 <= 40 and length - hp > MIN and length > RATIO * hp: jobs.append((length - hp, n, pin, length, [(p[i], p[i + 1]) for i in range(0, len(p), 2)]))
jobs.sort(reverse=True); f = open(out, 'w'); old = new = done = 0
for d, n, pin, length, pins in jobs:
    ends = [door(*p) for p in pins]
    if None in ends: print('no door', n); continue
    cells = set(c for e in ends for c in e); tree = {ends[0][-1]}; goals = {e[-1] for e in ends} - tree; steps = []
    while goals:
        r = way(tree, goals)
        if not r: break
        steps.append(r); tree |= set(r); goals -= tree
    if goals: print('no way', n); continue
    size = sum(len(r) - 1 for r in steps) * G / 1000
    if size > 0.75 * length: continue
    boxes = []
    for r in steps + [e for e in ends if len(e) > 1]:
        i = 0
        while i < len(r) - 1 or (i == 0 and len(r) == 1):
            j = min(i + 1, len(r) - 1); v = (r[j][0] - r[i][0], r[j][1] - r[i][1])
            while j + 1 < len(r) and (r[j + 1][0] - r[j][0], r[j + 1][1] - r[j][1]) == v: j += 1
            xs, ys = sorted((r[i][0], r[j][0])), sorted((r[i][1], r[j][1])); boxes.append((xs[0] - 1, ys[0] - 1, xs[1] + 2, ys[1] + 2)); i = j
            if len(r) == 1: break
        for c, e in zip(r, r[1:]): use[0 if c[1] == e[1] else 1][e] += 1
    f.write('guide %s %s\n' % (pin, ' '.join(str(max(0, v) * G) for b in boxes for v in b))); old += length; new += size; done += 1
print(f'{done} of {len(jobs)} detoured nets: {old/1000:.1f}mm of wire, planned {new/1000:.1f}mm')
