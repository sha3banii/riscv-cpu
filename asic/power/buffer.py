"""Stand-in for the layout tool's buffering, so that slews and loads are sane:
buffer trees on heavily loaded nets, and a clock tree. Works on Yosys JSON and
keeps every net name, so activity simulated on the unbuffered netlist applies.
    python3 buffer.py cells.lib sram.lib in.json out.json"""
import json, re, sys

WIRE = 0.008     # pF of wire per load, rough
LIMIT = 0.070    # pF one gate output may drive
LEAF = 0.150     # pF one tree buffer drives
CLK = ('CLK', 'CLKin', 'GATE', 'GATE_N')

cap = {}
for f in sys.argv[1:3]:
    cell = pin = None
    for l in open(f):
        if m := re.match(r'\s*cell\s*\(\s*"?(\w+)"?\s*\)', l): cell, pin = m[1], None
        elif m := re.match(r'\s*(?:pin|bus)\s*\(\s*"?(\w+)"?\s*\)', l): pin = m[1]
        elif pin and (m := re.match(r'\s*capacitance\s*:\s*"?([\d.eE+-]+)', l)): cap.setdefault((cell, pin), float(m[1]))

d = json.load(open(sys.argv[3]))
stats = {}
for mn, m in d['modules'].items():
    if m.get('attributes', {}).get('blackbox') or not m['cells']: continue
    nxt = 1 + max([b for n in m['netnames'].values() for b in n['bits'] if isinstance(b, int)] + [1])
    sinks, drv_strong = {}, set()
    for cn, c in m['cells'].items():
        for p, bits in c['connections'].items():
            if c['port_directions'][p] != 'input': continue
            for i, b in enumerate(bits):
                if isinstance(b, int):
                    sinks.setdefault(b, []).append((cap.get((c['type'], p), 0.003) + WIRE, cn, p, i))
    def tree(net, loads, limit, leaf, buf, tag):
        """Group loads under buffers until what is left fits the driver."""
        global nxt_id
        lvl = 0
        while sum(x[0] for x in loads) > limit and len(loads) > 1:
            groups, cur, tot = [], [], 0
            for x in loads:
                if cur and tot + x[0] > leaf: groups.append(cur); cur, tot = [], 0
                cur.append(x); tot += x[0]
            groups.append(cur)
            if len(groups) >= len(loads): break
            new = []
            for g in groups:
                out = nxt_id; nxt_id += 1
                name = f'{tag}_{out}'
                m['cells'][name] = {'hide_name': 0, 'type': buf, 'parameters': {}, 'attributes': {},
                    'port_directions': {'A': 'input', 'X': 'output'}, 'connections': {'A': [net], 'X': [out]}}
                m['netnames'][name + '_x'] = {'hide_name': 0, 'bits': [out], 'attributes': {}}
                for _, cn, p, i in g: m['cells'][cn]['connections'][p][i] = out
                new.append((cap[(buf, 'A')] + WIRE, name, 'A', 0))
                stats[tag] = stats.get(tag, 0) + 1
            loads = new; lvl += 1
        return lvl
    nxt_id = nxt
    for net, ls in list(sinks.items()):
        isck = lambda x: x[2] in CLK and not (x[2] == 'GATE' and 'dlclkp' in m['cells'][x[1]]['type'])   # there GATE is the enable
        ck = [x for x in ls if isck(x)]; rest = [x for x in ls if not isck(x)]
        if ck and mn == 'riscv_soc':
            lv = tree(net, ck, 0.05, 0.12, 'sky130_fd_sc_hd__clkbuf_8', 'ctsbuf'); print('clock net', len(ck), 'sinks,', lv, 'levels')
        if rest: tree(net, rest, LIMIT, LEAF, 'sky130_fd_sc_hd__buf_4', 'fobuf')
print(stats)
json.dump(d, open(sys.argv[4], 'w'))
