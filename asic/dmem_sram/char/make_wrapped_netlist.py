#!/usr/bin/env python3
"""Prepare the published sky130_sram_1kbyte_1rw1r_32x256_8 netlist for
characterization with OpenRAM 1.2.x and the installed sky130A PDK.

Three fixes, none of which changes the circuit:

1. Hierarchy: OpenRAM 1.2.x probes bitcells through a
   capped_replica_bitcell_array level that the 2021 (OpenRAM 1.1.15)
   netlist doesn't have. A wrapper subckt containing only the existing
   replica_bitcell_array instance supplies that level.

2. Device name: the bitcell's pull-up uses sky130_fd_pr__special_pfet_pass,
   which the PDK renamed to sky130_fd_pr__special_pfet_latch in 2023. The
   PDK keeps the old name as a legacy alias, but that alias's instance line
   puts the subckt name after the parameters, which ngspice cannot parse
   ("unknown subckt"), so no simulation of the macro ever runs. Using the
   current name directly is exactly what the alias resolves to.

3. Sense-enable probe: OpenRAM 1.2.x measures xbank0.s_en<port>, but in this
   netlist s_en<port> is a *port* of the bank (the control logic sits
   outside it), and ngspice only names a port's net at the parent level.
   Each such port is renamed and tied to an internal net s_en<port> through
   a 0V voltage source (an ideal short), so the node exists to be measured.

Usage: make_wrapped_netlist.py <published .sp> <output .sp> [<trimmed .sp>]
"""
import re
import sys

src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().split('\n')
txt = '\n'.join(lines)

m = re.search(r'^\.SUBCKT replica_bitcell_array ((?:.*\n\+.*)*.*)$', txt, re.M | re.I)
ports = re.sub(r'\n\+', ' ', m.group(1)).split()

out, inbank, changed, i = [], False, 0, 0
while i < len(lines):
    l = lines[i]
    if re.match(r'^\.SUBCKT bank\b', l, re.I):
        inbank = True
    elif inbank and re.match(r'^\.ENDS', l, re.I):
        inbank = False
    if inbank and re.match(r'^Xbitcell_array\b', l):
        j = i
        while j + 1 < len(lines) and lines[j + 1].startswith('+'):
            j += 1
        inst = ' '.join([lines[i]] + [x[1:] for x in lines[i + 1:j + 1]]).split()
        assert inst[-1] == 'replica_bitcell_array', inst[-1]
        inst[-1] = 'capped_replica_bitcell_array_wrap'
        out.append(' '.join(inst))
        changed += 1
        i = j + 1
        continue
    out.append(l)
    i += 1
assert changed == 1

wrap = ['',
        '* Hierarchy-only wrapper (no devices): gives the 2021 netlist the',
        '* capped_replica_bitcell_array level that OpenRAM 1.2.x probe paths expect.',
        '.SUBCKT capped_replica_bitcell_array_wrap ' + ' '.join(ports),
        'Xreplica_bitcell_array ' + ' '.join(ports) + ' replica_bitcell_array',
        '.ENDS capped_replica_bitcell_array_wrap', '']
k = next(n for n, l in enumerate(out) if re.match(r'^\.SUBCKT bank\b', l, re.I))
out = out[:k] + wrap + out[k:]

text = '\n'.join(out)

# Fix 3: alias each bank port s_en<n> to an internal node of the same name.
blines = text.split('\n')
s = next(n for n, l in enumerate(blines) if re.match(r'^\.SUBCKT bank\b', l, re.I))
e = s + 1
while blines[e].startswith('+'):
    e += 1
header = ' '.join([blines[s]] + [x[1:] for x in blines[s + 1:e]]).split()
sen = [p for p in header[2:] if re.fullmatch(r's_en\d+', p)]
header = [p + '_port' if p in sen else p for p in header]
aliases = ['V{0}_alias {0}_port {0} 0'.format(p) for p in sen]
blines[s:e] = [' '.join(header)] + aliases
text = '\n'.join(blines)
print('aliased bank ports:', ', '.join(sen))

n_alias =len(re.findall(r'\bsky130_fd_pr__special_pfet_pass\b', text))
text = re.sub(r'\bsky130_fd_pr__special_pfet_pass\b', 'sky130_fd_pr__special_pfet_latch', text)
open(dst, 'w').write(text)
print(f'{dst}: wrapper added, {n_alias} special_pfet_pass -> special_pfet_latch')


# ---------------------------------------------------------------------------
# Optional trimming (third argument): OpenRAM's own default characterization
# (trim_netlist = True) simulates a reduced netlist that keeps, in the bitcell
# array, only the cells on the accessed wordline and on the accessed bitline,
# so that row's wordline and that column's bitlines still carry their full
# load, and drops the other cells. sram_char.py forces trimming off, and
# OpenRAM's trim patterns (wl\d*_N) don't match this macro's net names
# (wl_0_N), so the same rule is applied here, by name. The probed cell is
# address 11111111, data bit 31: row 127, column 2*31 + 1 = 63
# (words_per_row = 2). Timing is unaffected by the removed cells; leakage
# power from a trimmed netlist under-counts the array and is not used.
if len(sys.argv) > 3:
    trimmed = sys.argv[3]
    # TRIM_ROW / TRIM_COL: the probed cell (defaults: the 1KB macro's).
    # 2KB 32x512 macro: 128 rows x 128 columns, words_per_row = 4, so
    # address all-ones, bit 31 is row 127, column 4*31 + 3 = 127.
    import os
    row = int(os.environ.get('TRIM_ROW', '127'))
    col = int(os.environ.get('TRIM_COL', '63'))
    keep = re.compile(r'\b(wl_[01]_%d|bl_[01]_%d|br_[01]_%d)\b' % (row, col, col))
    out_lines, in_ba, kept, dropped = [], False, 0, 0
    for l in text.split('\n'):
        if re.match(r'^\.SUBCKT bitcell_array\b', l, re.I):
            in_ba = True
        elif in_ba and re.match(r'^\.ENDS', l, re.I):
            in_ba = False
        if in_ba and l.startswith('Xbit_'):
            if keep.search(l):
                kept += 1
            else:
                dropped += 1
                continue
        out_lines.append(l)
    header = ['* WARNING: TRIMMED NETLIST (bitcell array reduced to row %d and' % row,
              '* column %d). For timing characterization only; not for LVS or power.' % col]
    open(trimmed, 'w').write('\n'.join(header + out_lines))
    print(f'{trimmed}: kept {kept} bitcells, dropped {dropped}')
