#!/usr/bin/env python3
"""Cycles of the two networks from the measured layer shapes:   nets.py <result.txt of run.sh>
Per shape: the cost of a repetition, (3 runs - 1 run) / 2. NVDLA: its simulator's cycles per output value or per
multiplication, whichever limits (docs/comparison.md)."""
import sys
R = {}
for l in open(sys.argv[1]):
    p = l.split(None, 3)
    if len(p) == 4 and p[0].isdigit(): R.setdefault(p[3].strip(), []).append((int(p[0]), int(p[1])))
c = {k: (b[0] - a[0]) / 2 for k, (a, b) in R.items()}
PATCH = 290 / 8 / 10      # core: cycles per word when it lays out patches (keyword spotting's first layer)
COPY = 3                  # core: cycles per word to pick every other pixel, assumed
def ic(rows):             # rows: rows of 3 taps, which needs a pixel pitch; otherwise one tap at a time
    t = ', rows of 3 taps' if rows else ', one tap at a time'
    L = [('first conv', max(16 * c['first conv 3x3x3>16, patches'], 1024 * 10 * PATCH)),
         ('2x 3x3x16>16', 2 * 128 * c['conv 3x3x16>16' + t]), ('3x3x16>32 /2', 32 * c['conv 3x3x16>32' + t]), ('3x3x32>32', 32 * c['conv 3x3x32>32' + t]),
         ('1x1x16>32 /2', 4 * c['1x1x16>32']), ('3x3x32>64 /2', 8 * c['conv 3x3x32>64' + t]), ('3x3x64>64', 8 * c['conv 3x3x64>64']), ('1x1x32>64 /2', c['1x1x32>64']),
         ('3 additions', 32 * c['add 32x16'] + 24 * c['add 8x64'])]
    return L + ([] if rows else [('picking pixels', (16384 + 8192) / 4 * COPY)])
D = [('48x48x8', 1, 0), ('48x24x16', 2, 1), ('24x24x32', 1, 0), ('24x24x32', 1, 1), ('12x12x64', 1, 0), ('12x12x64', 1, 1)] + [('6x6x128', 1, 0)] * 5 + [('6x6x128', 1, 1), ('3x3x256', 1, 0)]
def vww():                # depthwise with stride 2 runs with stride 1, and the core picks the pixels
    size = {'48x48x8': 18432, '48x24x16': 9216, '24x24x32': 4608, '12x12x64': 2304, '6x6x128': 1152, '3x3x256': 0}
    return [('first conv', max(36 * c['first conv 3x3x3>8, patches'], 2304 * 8 * PATCH)), ('depthwise', sum(n * c['dw ' + s] for s, n, _ in D)),
            ('picking pixels', sum(size[s] / 4 * COPY for s, _, x in D if x)),
            ('pointwise', 36 * c['1x1x8>16'] + 9 * c['1x1x16>32'] + 9 * c['1x1x32>32'] + 2.25 * (c['1x1x32>64'] + c['1x1x64>64']) + c['1x1x64>128']
             + 4.5 * 5 * c['1x1x128>128'] + 9 / 8 * 2 * c['1x1x128>128'] + 9 / 8 * 4 * c['1x1x256>64'])]
OUT, MAC, DW = 1.485, 1.06, 1.56       # NVDLA, measured: cycles per output; per 64 multiplications in 3x3 layers; per output, depthwise
n = lambda out, m64: max(OUT * out, MAC * m64)
nic = [('convolutions', n(16384, 18432) + 2 * n(16384, 36864) + 2 * n(8192, 18432) - n(8192, 18432) + n(8192, 36864) + n(8192, 2048) + n(4096, 18432) + n(4096, 36864) + n(4096, 2048)), ('3 additions', 28672 * OUT)]
do = [18432, 9216, 18432, 4608, 9216, 2304] + [4608] * 5 + [1152, 2304]
pw = [(36864, 4608), (18432, 4608), (18432, 9216), (9216, 4608), (9216, 9216), (4608, 4608)] + [(4608, 9216)] * 5 + [(2304, 4608), (2304, 9216)]
nv = [('first conv', n(18432, 20736)), ('depthwise', DW * sum(do)), ('pointwise', sum(max(OUT * o, 10172 / 9216 * m) for o, m in pw))]
for name, L, macs in (('IC, ours today', ic(0), 12501632), ('IC, ours with a pixel pitch', ic(1), 12501632), ('IC, NVDLA', nic, 12501632), ('VWW, ours', vww(), 7489664), ('VWW, NVDLA', nv, 7489664)):
    t = sum(v for _, v in L); print(f'{name}: {t:,.0f} cycles, {macs / 64 / t:.0%} of 64 multipliers;', ', '.join(f'{k} {v:,.0f}' for k, v in L))
