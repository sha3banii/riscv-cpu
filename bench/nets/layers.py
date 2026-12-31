#!/usr/bin/env python3
"""Layer shapes of MLPerf Tiny's two larger networks as accelerator operations.     layers.py <out dir>
Random data; the expected outputs come from numpy. Writes, per case and for 1 and 3 repetitions, c<i>.hex (address, data
to load), w<i>.hex (address, data expected) and cases.txt; tb_layers.sv runs them on the whole user design."""
import struct, sys
import numpy as np
out = sys.argv[1]; rng = np.random.default_rng(5); DESC, TOP = 0xB400, 0xB400
def rq(x, m, s):                                     # TFLite's two roundings
    p = x.astype(object) * m; h = np.array([int(v + (1 << 30) if v >= 0 else v + 1 - (1 << 30)) for v in p.ravel()], object)
    h = np.array([v >> 31 if v >= 0 else -((-v) >> 31) for v in h], np.int64).reshape(x.shape)
    r = h & ((1 << s) - 1); t = ((1 << s) - 1 >> 1) + (h < 0)
    return np.clip((h >> s) + (r > t), -128, 127).astype(np.int8)
class Mem:
    def __init__(self): self.b = bytearray(0xC000); self.u = np.zeros(0x3000, bool); self.p = 0
    def new(self, n, data=None):
        a = self.p; self.p += n + -n % 8; assert self.p <= TOP, hex(self.p)
        if data is not None: self.put(a, data)
        return a
    def put(self, a, d): self.b[a:a + len(d)] = d; self.u[a // 4:(a + len(d) + 3) // 4] = True
i8 = lambda *s: rng.integers(-128, 128, s, np.int64)
par = lambda m, b, M, s: m.new(8 * len(b), b''.join(struct.pack('<Ii', (int(v) & 0xFFFFFF) | s << 24, M) for v in b))
def matmul(npx, oc, ks, pitch=0):     # one output tile; ks: bytes per row of each operation in the chain; pitch: bytes from pixel to pixel
    m = Mem(); d = []; acc = rng.integers(-5000, 5000, oc); s = 8; M = 0x60000000; pr = par(m, acc, M, s); acc = np.tile(acc, (npx, 1))
    o = m.new(npx * oc); m.p = max(m.p, 0x800); sums = m.new(3 * npx * oc) if len(ks) > 1 else 0; m.p += -m.p % 0x2000 if sum(ks) * oc < 0x6000 else 0
    for i, k in enumerate(ks):
        g = pitch or k; v = i8(max((npx - 1) * g + k, 8)); x = np.stack([v[g * p:g * p + k] for p in range(npx)])
        w = i8(oc, k) // 2; acc = acc + x @ w.T
        a = m.new(len(v), v.astype(np.int8).tobytes()); st = m.new(oc * k, w.astype(np.int8).tobytes())
        d.append([(k // 4 - 1) << 4 | (oc // 8 - 1) << 8 | (i > 0) << 24 | (i < len(ks) - 1) << 25, a, st, o, sums, npx | oc << 16, (g - k) & 0xFFFF, pr])
    return m, d, o, rq(acc, M, s), npx * oc * sum(ks)
def depthwise(w, h, c, kw=3, kh=3, pad=1):
    m = Mem(); x = i8(h, w, c); k = i8(kh, kw, c) // 2; b = rng.integers(-3000, 3000, c); s, M = 6, 0x60000000; pr = par(m, b, M, s)
    oh, ow = h + 2 * pad - kh + 1, w + 2 * pad - kw + 1; xp = np.pad(x + 128, ((pad, pad), (pad, pad), (0, 0))); acc = np.tile(b, (oh, ow, 1))
    for i in range(kh):
        for j in range(kw): acc = acc + xp[i:i + oh, j:j + ow] * k[i, j]
    st = m.new(kw * kh * c, k.reshape(kw * kh, c // 8, 8).transpose(1, 0, 2).astype(np.int8).tobytes())
    a = m.new(w * h * c, x.astype(np.int8).tobytes()); o = m.new(ow * oh * c)
    return m, [[1 | (kw * kh - 1) << 4 | (c // 8 - 1) << 8, a, st, o, c | w * c << 16, ow * c | c << 16, w - 1 | (h - 1) << 8 | (ow - 1) << 16 | (oh - 1) << 24,
                pr | (kw - 1) << 16 | (kh - 1) << 24 | pad << 31]], o, rq(acc, M, s), ow * oh * c * kw * kh
C = [('conv 3x3x16>16, one tap at a time', matmul(8, 16, [16] * 9)), ('conv 3x3x16>32, one tap at a time', matmul(8, 32, [16] * 9)),
     ('conv 3x3x32>32, one tap at a time', matmul(8, 32, [32] * 9)), ('conv 3x3x32>64, one tap at a time', matmul(8, 64, [32] * 9)),
     ('conv 3x3x64>64', matmul(8, 64, [64] * 9)),
     ('conv 3x3x16>16, rows of 3 taps', matmul(8, 16, [48] * 3, 16)), ('conv 3x3x16>32, rows of 3 taps', matmul(8, 32, [48] * 3, 32)),
     ('conv 3x3x32>32, rows of 3 taps', matmul(8, 32, [64, 32] * 3, 32)), ('conv 3x3x32>64, rows of 3 taps', matmul(8, 64, [64, 32] * 3, 64)),
     ('first conv 3x3x3>16, patches', matmul(64, 16, [40])), ('first conv 3x3x3>8, patches', matmul(64, 8, [32])),
     ('1x1x8>16', matmul(64, 16, [8])), ('1x1x16>32', matmul(64, 32, [16])), ('1x1x32>32', matmul(64, 32, [32])), ('1x1x32>64', matmul(64, 64, [32])),
     ('1x1x64>64', matmul(64, 64, [64])), ('1x1x64>128', matmul(36, 128, [64])), ('1x1x128>128', matmul(8, 128, [64] * 2)), ('1x1x256>64', matmul(8, 64, [64] * 4)),
     ('1x1x64>112', matmul(36, 112, [64])), ('1x1x112>64', matmul(8, 64, [64, 48])), ('1x1x64>32', matmul(36, 32, [64])), ('1x1x32>24', matmul(36, 24, [32])),
     ('1x1x24>24', matmul(36, 24, [24])), ('1x1x24>32', matmul(36, 32, [24])), ('1x1x32>32, 9 pixels', matmul(9, 32, [32])), ('1x1x32>24, 9 pixels', matmul(9, 24, [32])),
     ('dw 48x4x8, a strip', depthwise(50, 6, 8, pad=0)), ('dw 48x4x16, a strip', depthwise(50, 6, 16, pad=0)), ('dw 24x4x32, a strip', depthwise(26, 6, 32, pad=0)), ('dw 12x4x64, a strip', depthwise(14, 6, 64, pad=0)),
     ('dw 48x48x8', depthwise(48, 48, 8)), ('dw 48x24x16', depthwise(48, 24, 16)), ('dw 24x24x32', depthwise(24, 24, 32)), ('dw 12x12x64', depthwise(12, 12, 64)),
     ('dw 6x6x128', depthwise(6, 6, 128)), ('dw 3x3x256', depthwise(3, 3, 256)), ('add 32x16', depthwise(32, 2, 16, 1, 2, 0)), ('add 8x64', depthwise(8, 2, 64, 1, 2, 0))]
n = 0; t = []
for name, (m, d, o, y, macs) in C:
    for rep in (1, 3):
        q = d * rep; assert len(q) <= 96
        for i, e in enumerate(q): m.put(DESC + 32 * i, struct.pack('<8I', e[0] | (i == len(q) - 1) << 2, *e[1:]))
        W = struct.unpack('<12288I', m.b)
        open(f'{out}/c{n}.hex', 'w').write('\n'.join('%04x%08x' % (4 * i, W[i]) for i in np.flatnonzero(m.u)) + '\n')
        Y = struct.unpack(f'<{y.size // 4}I', y.tobytes()); open(f'{out}/w{n}.hex', 'w').write('\n'.join('%04x%08x' % (o + 4 * i, v) for i, v in enumerate(Y)) + '\n')
        t.append(f'{int(m.u.sum())} {len(Y)} {macs * rep} {name}'); n += 1
open(f'{out}/cases.txt', 'w').write('\n'.join(t) + '\n')
