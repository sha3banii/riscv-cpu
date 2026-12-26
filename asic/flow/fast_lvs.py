"""LVS in seconds for standard-cell blocks:  fast_lvs.py layout.spice netlist.pnl.v top

Netgen searches for a matching between two circuits of anonymous cells. After
OpenROAD the layout's cells still carry the netlist's names, so the matching is
known and only has to be checked. It passes only if every cell of either side is
on the other with the same type, and all pins, power included, and all ports
connect alike under a one-to-one matching of nets. That is a proof that the two
circuits are the same. Net names play no part. A pass therefore means what
netgen's does with cells as black boxes; if names were changed it fails, and
netgen has to decide. Like netgen, it trusts Magic's extraction of the wires.
"""
import re, sys

def spice(path, top):
    lines = []
    for l in open(path):
        l = l.rstrip('\n')
        if l.startswith('+'): lines[-1] += l[1:]
        elif l and l[0] != '*': lines.append(l)
    pins, cells, ports, inside = {}, {}, None, False
    for l in lines:
        w = l.split()
        k = w[0].lower()
        if k == '.subckt':
            pins[w[1]] = w[2:]; inside = w[1] == top
            if inside: ports = w[2:]
        elif k == '.ends': inside = False
        elif inside:
            if w[0][0] not in 'Xx': sys.exit('not a cell in the top circuit: ' + l[:80])
            n = clean(w[0][1:]).replace('/', '_')
            if n in cells: sys.exit('cell twice in the layout: ' + n)
            if len(pins[w[-1]]) != len(w) - 2: sys.exit('pin count: ' + l[:80])
            cells[n] = (w[-1], dict(zip(pins[w[-1]], map(clean, w[1:-1]))))
    if ports is None: sys.exit('no circuit ' + top)
    return cells, {clean(p) for p in ports}

clean = lambda s: s.replace('\\', '')

def verilog(path, top):
    t = open(path).read()
    t = re.sub(r'//[^\n]*|/\*.*?\*/|\(\*.*?\*\)', '', t, flags=re.S)
    if re.findall(r'\bmodule\s+(\S+)', t) != [top]: sys.exit('expected the single flat module ' + top)
    ports, alias = set(), {}          # assign port = net: one net, under the port's name
    for m in re.finditer(r'^\s*(?:input|output|inout)\s+(?:wire\s+)?(?:\[(\d+):(\d+)\]\s*)?([^;]+);', t, re.M):
        for n in m[3].split(','):
            n = clean(n.strip())
            if m[1] is None: ports.add(n)
            else: ports |= {f'{n}[{i}]' for i in range(min(int(m[1]), int(m[2])), max(int(m[1]), int(m[2])) + 1)}
    for m in re.finditer(r'^\s*assign\s+(.*?)\s*=\s*(.*?)\s*;', t, re.M):
        x, y = (clean(re.sub(r'\s', '', g)) for g in m.groups())
        if x not in ports or y in ports or y in alias or not re.fullmatch(r'[^{}\':]+', y):
            sys.exit('assign not understood: ' + m[0].strip())
        alias[y] = x
    cells = {}
    for m in re.finditer(r'^\s*(sky130_\w+|CF_\w+)\s+(\\\S+|\w+)\s*\((.*?)\)\s*;', t, re.M | re.S):
        n = clean(m[2]).replace('/', '_')         # as Magic writes it
        if n in cells: sys.exit('cell twice in the netlist: ' + n)
        c = {}
        for p, x in re.findall(r'\.(\w+)\s*\(\s*(\{.*?\}|\\\S+\s*(?:\[\d+\])?|[^(){}]*?)\s*\)(?=\s*(?:,|$))', m[3], re.S):
            bits = [x]
            if x[:1] == '{':         # bus pin of a macro, highest bit first
                bits = [y.strip() for y in re.split(r',(?=\s)', x[1:-1])]
            for i, y in enumerate(reversed(bits)):
                if "'" in y or ':' in y or not y and x[:1] == '{': sys.exit(f'constant or range on {n}.{p}: not supported')
                y = clean(re.sub(r'\s', '', y))
                c[p if x[:1] != '{' else f'{p}[{i}]'] = alias.get(y, y) or None
        cells[n] = (m[1], c)
    kinds = len(re.findall(r'^\s*[A-Za-z_]\w*\s+(?:\\\S+|\w+)\s*\(\s*\.', t, re.M))
    if kinds != len(cells): sys.exit(f'{kinds} instances in the netlist, {len(cells)} understood')
    return cells, ports

def compare(a, ap, b, bp):
    """a: layout, b: netlist -> list of differences"""
    err = [f'cell only in the layout: {n} {a[n][0]}' for n in a.keys() - b.keys()]
    err += [f'cell only in the netlist: {n} {b[n][0]}' for n in b.keys() - a.keys()]
    err += [f'port only in the layout: {n}' for n in ap - bp] + [f'port only in the netlist: {n}' for n in bp - ap]
    ab, ba = {}, {}
    def pair(x, y, where):
        if ab.setdefault(x, y) != y: err.append(f'{where}: layout net {x} is {ab[x]} elsewhere, {y} here (short, or swapped)')
        elif ba.setdefault(y, x) != x: err.append(f'{where}: netlist net {y} is {ba[y]} elsewhere, {x} here (open, or swapped)')
    for p in sorted(ap & bp): pair(p, p, 'port ' + p)
    for n in a.keys() & b.keys():
        (ta, ca), (tb, cb) = a[n], b[n]
        if ta != tb: err.append(f'{n}: {ta} in the layout, {tb} in the netlist'); continue
        if cb.keys() - ca.keys(): err.append(f'{n}: pins {cb.keys() - ca.keys()} not in the layout'); continue
        for p, x in ca.items():          # an unconnected pin is a net of its own
            pair(x, cb.get(p) or ('unconnected', n, p), f'{n}.{p}')
    return err, len(ab)

if __name__ == '__main__':
    (a, ap), (b, bp) = spice(sys.argv[1], sys.argv[3]), verilog(sys.argv[2], sys.argv[3])
    err, nets = compare(a, ap, b, bp)
    print(f'layout {len(a)} cells, netlist {len(b)} cells, {len(bp)} ports, {nets} nets')
    for e in err[:20]: print('  ' + e)
    print(f'LVS FAILED: {len(err)} differences' if err else 'LVS PASSED: the circuits match')
    sys.exit(bool(err))
