#!/usr/bin/env python3
"""Visual wake words (MLPerf Tiny) for the accelerator in 64KB of data memory:   vww_model.py <vww_96_int8.tflite> <out dir> <images.npy | n>
Channels that nothing depends on are left out (bench/nets/prune.py). Up to layer 7 the network runs in strips: the host
loads 8 rows of the image, the core runs one pass of operations over all these layers, and so on 12 times; then the rest
runs on whole maps. README.md describes the memory. Writes load.hex (once), x<i>.hex (the image strips, address and
data), want.hex (TensorFlow Lite's outputs) and vww_gen.h (addresses for vww.c). Everything is first run on a plain
Python model of the accelerator's operations and compared with TensorFlow Lite."""
import math, os, struct, sys, warnings; warnings.filterwarnings('ignore')
import numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'nets'))
from prune import load, fold, prune, rq
from ai_edge_litert.interpreter import Interpreter, OpResolverType
model, out, imgs = sys.argv[1:4]
_, L = load(model); L = prune(fold(L), 8); CV = [l for l in L if l['k'] != 'pool']
TOP = 0x10000; mem = bytearray(TOP); used = np.zeros(TOP // 4, bool)
def put(a, d): mem[a:a + len(d)] = d; used[a // 4:(a + len(d) + 3) // 4] = True

# ---- weights and parameters, in the accelerator's ranges ----
def one(acc, l, c):
    k = dict(m=l['m'][c], e=l['e'][c], zo=l['zo'])
    if l['single']: return np.clip(((acc * k['m'] + (1 << (30 + int(k['e'])))) >> (31 + int(k['e']))) + k['zo'], -128, 127)
    return rq(np.asarray(acc, object if k['e'] > 31 else np.int64), k)
def normal(l):
    """The same outputs with shifts up to 15 and 24-bit sums."""
    W = l['W'] if l['k'] == 'dw' else np.moveaxis(l['W'], 0, -1); W = W.reshape(-1, W.shape[-1]); con = low = 0
    for c in range(len(l['b'])):
        w = W[:, c]; b = int(l['b'][c]); lo, hi = b + 255 * int(w[w < 0].sum()), b + 255 * int(w[w > 0].sum())
        v = [int(one(np.array([x], object), l, c)[0]) for x in (lo, hi)]
        if v[0] == v[1]:                               # the output never changes: no weights, the constant as bias
            w[:] = 0; l['b'][c], l['m'][c], l['e'][c] = 2 * (v[0] - l['zo']), 1 << 30, 0; con += 1; continue
        if l['e'][c] > 15:                             # halve the multiplier; checked for every sum that can occur
            x = np.arange(lo, hi + 1); want = one(x, l, c); q = int(l['e'][c]) - 15
            m = int(l['m'][c]) >> q; l['e'][c] = 15; low += 1
            for db, dm in sorted(((i, j) for i in range(-3, 4) for j in range(-400, 401, 100)), key=lambda v: abs(v[0]) + abs(v[1])):
                l['m'][c] = m + dm
                if (one(x + db, l, c) == want).all(): break
            else: raise SystemExit(f'channel {c}: no equal multiplier')
            l['b'][c] += db
        assert l['e'][c] >= 0 and max(abs(lo), abs(hi)) < 1 << 23
    l['W'] = W; return con, low              # [weight][output channel]
for l in CV: l['W'] = l['W'].copy(); l['b'] = l['b'].copy(); l['m'] = l['m'].copy(); l['e'] = l['e'].copy(); l['n'] = normal(l)
print('channels with constant output:', sum(l['n'][0] for l in CV), ' with a rescaled multiplier:', sum(l['n'][1] for l in CV))

# ---- what the accelerator reads: weights, then parameters ----
at = 0
def add(d):
    global at
    a = at; put(a, d); at += len(d) + -len(d) % 8; return a
def params(b, m, e): return b''.join(struct.pack('<Ii', (int(x) & 0xFFFFFF) | int(y) << 24, int(z)) for x, z, y in zip(b, m, e))
i8 = lambda a: np.asarray(a).astype(np.int8).tobytes()
c0 = CV[0]; W0 = c0['W'].reshape(9, 3, 8)            # taps, colours, outputs; the pixels start at 4 places within 8 bytes
ph = np.zeros((4, 2, 8, 24), np.int64)               # [place][column of 8 bytes][output][row of the kernel, byte]
for q, sh in enumerate((0, 6, 4, 2)):
    for t in range(9):
        for k in range(3): p = sh + 3 * (t % 3) + k; ph[q, p // 8, :, 8 * (t // 3) + p % 8] = W0[t, k]
c0['w'] = add(i8(ph.transpose(0, 2, 1, 3)))          # an output's 48 weights in one piece
for i in (12, 14, 10, 8, *(i for i in range(1, len(CV)) if i not in (12, 14, 10, 8))):
    l = CV[i]; W = l['W']; oc = len(l['b'])
    if l['k'] == 'dw':                                # the strips' layers run along the rows (turned), so their kernels are turned too
        W = W.reshape(3, 3, oc // 8, 8); l['w'] = add(i8((W.transpose(1, 0, 2, 3) if i < 8 else W).reshape(9, oc // 8, 8).transpose(1, 0, 2)))
    elif i == 14: l['w'] = add(i8(W.reshape(112, oc).T[:, :64])); l['w2'] = add(i8(W.reshape(112, oc).T[:, 64:]))
    elif l['k'] == 'fc': l['w'] = add(i8(np.concatenate([W.T, np.zeros((6, W.shape[0]), int)])))
    else: l['w'] = add(i8(W.reshape(-1, oc).T))
ONE, TWO, ZERO = add(b'\1' * 72), add(b'\2' * 8 + bytes(8)), add(bytes(16))
nweights = at
for l in CV:
    b = l['b'] + (0 if l['k'] == 'dw' else 128 * l['W'].reshape(-1, len(l['b'])).sum(0)); m, e = l['m'], l['e']; n = -len(b) % 8
    l['p'] = add(params(*(np.concatenate([v, np.zeros(n, int)]) for v in (b, m, e))))
SAME = add(params([0] * 8, [1 << 30] * 8, [0] * 8))                       # (x + 128) * 2 / 2
MEAN = add(params([0] * 8, [round((1 << 31) / 9)] * 8, [0] * 8))          # / 9, rounded once; there are no ties

# ---- operations ----
def mm(x, w, y, npx, k, oc, p, gap=0, pitch=0, zo=-128, single=0, ld=0, sv=0, sums=0):
    assert k % 8 == 0 and oc % 8 == 0
    # Swapped (weights in the buffer, pixels streamed): the same result; taken where it is faster.
    b = k // 8; plain = npx * b + -(-npx // 8) * oc * max(b, 3.6); swap = oc * b + oc // 8 * (npx * max(b, 2) + 6)
    sw = int(not (ld or sv) and not (oc >= 64 and npx >= 64) and swap < plain)
    return [sw << 26 | single << 1 | (k // 4 - 1) << 4 | (oc // 8 - 1) << 8 | (zo & 255) << 16 | ld << 24 | sv << 25, x, w, y, sums, npx | (pitch or oc) << 16, gap & 0xFFFF, p]
def dw(x, w, y, wi, hi, c, p, px, row, oc=0, orow=0, kw=3, kh=3, pad=0, zo=-128, rew=0):
    nx, ny = wi + 2 * pad - kw + 1, hi + 2 * pad - kh + 1; oc = oc or c
    return [1 | rew << 3 | (kw * kh - 1) << 4 | (c // 8 - 1) << 8 | (zo & 255) << 16, x, w, y, px & 0xFFFF | (row & 0xFFFF) << 16, (orow or nx * oc) | oc << 16,
            wi - 1 | (hi - 1) << 8 | (nx - 1) << 16 | (ny - 1) << 24, p | (kw - 1) << 16 | (kh - 1) << 24 | pad << 31]
def copy(x, y, wi, h, px=8, row=0, oc=8, orow=0, w=None):   # 8 bytes per step; a kernel of 1 x 2 whose second weight is 0
    return dw(x, TWO if w is None else w, y, wi, h + 1, 8, SAME, px, row or 8 * wi, oc, orow or 8 * wi, 1, 2)
def full(i, x, y, npx, **a): l = CV[i]; return mm(x, l['w'], y, npx, l['W'].shape[-2], len(l['b']), l['p'], **a)
def deep(i, x, y, wi, hi, px=0, row=0, **a):
    l = CV[i]; c = len(l['b'])
    if i < 8: return dw(x, l['w'], y, hi, wi, c, l['p'], row or wi * c, px or c, (wi - 2) * c, c)      # turned: a step in x is a row of the map
    return dw(x, l['w'], y, wi, hi, c, l['p'], px or c, row or wi * c, **a)

# Memory after the parameters: the two lists, then the maps. In the strips' part each buffer holds the rows still needed
# (old) followed by the new ones, so an operation finds its input rows in one piece.
N1, N2 = 19, 29
LIST1 = add(bytes(32 * N1)); LIST2 = add(bytes(32 * N2)); base = at; END = 0xFE80      # above: vww.c's constants, stack, results
def buf(n):
    global at
    a = at; at += n; return a
XJ = 37 * 24; XA = buf(4 * XJ)    # the image: 3 rows for each of 4 output rows, in columns of 8 bytes; layers 1, 3, 5 and 7 also use this place
XS = buf(288)                     # the image row that the next strip needs too
L7 = buf(4608)                    # layer 7's output, 12 rows; the last 3 come after the first layer's operations are done:
LIST0 = L7 + 9 * 384              # so these are here until then
R0 = 50 * 8; B0 = buf(6 * R0)     # layer 0: 2 old + 4 new rows, a pixel of padding on both sides
R4 = 26 * 32; B4 = buf(4 * R4)    # layer 4: 2 + 2, the same
assert XA >> 13 == XA + 4 * XJ - 1 >> 13 < B0 >> 13              # different 8KB blocks: the accelerator's two ports work at the same time
R6 = 25 * 32; B6 = buf(2 * R6)    # layer 6: 2 + 2, padding on the right; its new rows share their place with layer 2's
R2 = 49 * 16; NEW = buf(4 * R2)   # layer 2: 4 new rows, last one first, then the old one
O2 = buf(R2)
print(f'weights {nweights}, parameters {LIST1 - nweights}, lists {base - LIST1}, maps {at - base} of {END - base}'); assert at <= END, at - END
r2 = lambda k: NEW + (4 - k) * R2                                         # layer 2's row k, 0 the old one
list0 = [copy(XS, XA, 36, 1, oc=24), copy(XA + 16, XA + XJ, 36, 3, px=24, row=XJ, oc=24, orow=XJ)]   # the kept image row back in place; rows used twice
for j in range(4):
    for q in range(4):
        list0.append(mm(XA + XJ * j + 24 * (0, 0, 1, 2)[q], c0['w'] + 384 * q, B0 + (2 + j) * R0 + 8 * (1 + q), 12, 48, 8, c0['p'], gap=24, pitch=32))
list0.append(copy(XA + 3 * XJ + 16, XS, 36, 1, px=24)); N0 = len(list0); assert N0 * 32 <= 3 * 384
list1 = [copy(NEW, NEW + 768, 2, 4, row=R2, orow=R2, w=ZERO),             # padding right of layer 2's new rows
         deep(1, B0, XA, 50, 6), copy(B0 + 4 * R0, B0, 2, R0 // 8)] + [full(2, XA + 384 * j, r2(1 + j), 48) for j in range(4)]
A1 = len(list1)                                                           # the lower edge: layer 2 needs a padding row here
list1 += [deep(3, r2(0), XA, 49, 5, row=-R2), copy(r2(4), r2(0), 2, R2 // 16),
          copy(B6, B6 + 2 * R6 + 768, 4, 2, row=R6, orow=R6, w=ZERO)] + [full(4, XA + 2 * j * 47 * 16, B4 + (2 + j) * R4 + 32, 24, gap=16) for j in range(2)]
A2 = len(list1)                                                           # and layer 4 here
list1 += [deep(5, B4, XA, 26, 4, row=R4), copy(B4 + 2 * R4, B4, 2, R4 // 8)] + [full(6, XA + 768 * j, B6 + (2 + j) * R6, 24) for j in range(2)]
A3 = len(list1)
list1 += [deep(7, B6, XA, 25, 3), copy(XA, L7, 4, 12, row=64), copy(B6 + 2 * R6, B6, 2, R6 // 8)]
PICK = LIST1 + 32 * (A3 + 1) + 12; assert len(list1) == N1, len(list1)
# whole maps: from one end of the memory to the other and back
P, Q = base, END - 9216; assert Q >= P + 9216 and Q >= L7 + 4608
S14 = P + 4032; assert S14 + 40 * 64 * 3 <= Q + 9216 - 2304
list2 = [full(8, L7, Q, 144), deep(9, Q, P, 12, 12, pad=1), full(10, P, Q, 144), deep(11, Q, P, 12, 12, pad=1)]
list2 += [full(12, P + (2 * r + 1) * 768 + 64, Q + r * 672, 6, gap=64) for r in range(6)] + [deep(13, Q, P, 6, 6, pad=1)]
l = CV[14]; Q2 = Q + 9216 - 2304
list2 += [mm(P, l['w'], Q2, 36, 64, 64, l['p'], gap=48, sv=1, sums=S14), mm(P + 64, l['w2'], Q2, 36, 48, 64, l['p'], gap=64, ld=1, sums=S14)]
x, y = Q2, P
for i in range(15, 23):
    list2.append(deep(i, x, y, 6, 6, pad=1) if i % 2 else full(i, x, y, 36)); x, y = y, (Q if y == P else P)
list2 += [deep(23, x, y, 6, 6, pad=1)] + [full(24, y + (2 * r + 1) * 192 + 32, x + 96 * r, 3, gap=32) for r in range(3)] + [deep(25, x, y, 3, 3, pad=1), full(26, y, x, 9)]
l = CV[27]; assert (l['zi'], len(list2)) == (-128, N2 - 2), len(list2)
FCO = Q + 1024; list2 += [dw(x, ONE, y, 3, 3, 24, MEAN, 24, 72, rew=1), mm(y, l['w'], FCO, 1, 24, 8, l['p'], zo=l['zo'], single=1)]
def pack(lst): return b''.join(struct.pack('<8I', *(v & 0xFFFFFFFF for v in (d[0] | (i == len(lst) - 1) << 2, *d[1:]))) for i, d in enumerate(lst))
put(LIST1, pack(list1)); put(LIST2, pack(list2))

# ---- a plain model of the operations ----
M = np.frombuffer(mem, np.uint8).copy(); S8 = lambda v: v.astype(np.int8).astype(np.int64)
def fetch(a, n): return M[(a + np.arange(n)) & 0xFFFF]
def par(p, oc):
    v = np.array(struct.unpack(f'<{2 * oc}I', fetch(p, 8 * oc).tobytes()), np.int64); b = v[::2] & 0xFFFFFF
    return np.where(b >> 23, b - (1 << 24), b), v[1::2], v[::2] >> 24
def execute(lst):
    for w0, x, w, y, r4, r5, r6, r7 in ([v & 0xFFFFFFFF for v in d] for d in lst):
        k, oc = (w0 >> 4 & 15) + 1, ((w0 >> 8 & 255) + 1) * 8; zo = (w0 >> 16 & 255) ^ 128; zo -= 128; pitch = r5 >> 16
        if w0 & 1:
            px, row, orow = r4 & 0xFFFF, r4 >> 16, r5 & 0xFFFF; row -= (row >> 15) << 16
            wi, hi, nx, ny = ((r6 >> s & 255) + 1 for s in (0, 8, 16, 24)); kw, kh, pad = (r7 >> 16 & 31) + 1, (r7 >> 24 & 127) + 1, r7 >> 31
            rew = w0 >> 3 & 1; g = oc // 8; W = S8(fetch(w, 8 * k * (1 if rew else g))).reshape(-1, k, 8); W = np.concatenate([W[0 if rew else c] for c in range(g)], 1)
            p = r7 & 0xFFFF; b, m, e = par(p, 8 if rew else oc); b, m, e = (np.resize(v, oc) for v in (b, m, e))
            ad = (x + np.arange(hi)[:, None, None] * row + np.arange(wi)[:, None] * px + np.arange(oc)) & 0xFFFF
            v = np.pad(S8(M[ad]) + 128, ((pad, pad), (pad, pad), (0, 0))); acc = np.tile(b, (ny, nx, 1))
            for i in range(kh):
                for j in range(kw): acc = acc + v[i:i + ny, j:j + nx] * W[i * kw + j]
            q = dict(m=m, e=e, zo=zo); ya = (y + np.arange(ny)[:, None, None] * orow + np.arange(nx)[:, None] * pitch + np.arange(oc)) & 0xFFFF
        else:
            n, gap = r5 & 0xFFFF, r6 & 0xFFFF; k *= 4; gap -= (gap >> 15) << 16
            v = S8(M[(x + np.arange(n)[:, None] * (k + gap) + np.arange(k)) & 0xFFFF]); W = S8(fetch(w, k * oc)).reshape(oc, k)
            q = par(r7 & 0xFFFF, oc); acc = v @ W.T
            sa = r4 + 3 * 8 * (oc * (np.arange(n)[:, None] // 8) + np.arange(oc)) + 3 * (np.arange(n)[:, None] % 8)
            if w0 >> 24 & 1: t = M[sa] + (M[sa + 1].astype(np.int64) << 8) + (M[sa + 2].astype(np.int64) << 16); acc = acc + np.where(t >> 23, t - (1 << 24), t)
            else: acc = acc + q[0]
            assert abs(acc).max() < 1 << 23
            if w0 >> 25 & 1:
                for i in range(3): M[sa + i] = acc >> 8 * i & 255
                continue
            q = dict(m=q[1], e=q[2], zo=zo); ya = (y + np.arange(n)[:, None] * pitch + np.arange(oc)) & 0xFFFF
        if w0 & 2: r = np.clip(((acc * q['m'] + (1 << (30 + q['e']))) >> (31 + q['e'])) + zo, -128, 127)
        else: r = rq(acc, q)
        M[ya] = r.astype(np.uint8)
def fill(a, n): M[a:a + n] = 128
def strip(X, i):                                       # what the host writes before pass i: (address, 8 bytes)
    X = X.astype(np.int8).view(np.uint8).reshape(96, 288); r = [(XS + b, X[0, b:b + 8]) for b in range(0, 288, 8)] if i == 0 else []
    return r + [(XA + (k - 1) // 2 * XJ + 3 * b + 16 - 8 * (k % 2), X[8 * i + k, b:b + 8]) for k in range(1, 9) if 8 * i + k < 96 for b in range(0, 288, 8)]
def whole_run(X):                                      # as vww.c does it
    fill(B0, 6 * R0); fill(B4, 4 * R4)
    def go(l, i):
        l = [list(d) for d in l]
        if i is not None: l = [[*d[:3], L7 + 384 * (i - 2) if i >= 2 else XA + 1024, *d[4:]] if d[1:4] == [XA, TWO, L7] else d for d in l]
        execute(l)
    for i in range(14):
        if i < 12:
            for a, d in strip(X, i): M[a:a + 8] = d
            for j in range(4): fill(XA + j * XJ + 36 * 24, 24)
            if i == 11:
                for b in range(36): fill(XA + 3 * XJ + 24 * b + 16, 8)
            go(list0, None); go(list1, i)
            if i == 0: fill(B4, R4)
        elif i == 12: fill(B0 + 2 * R0, R0); go(list1[:A1], i); fill(r2(2), R2); go(list1[A1:A2], i); fill(B4 + 3 * R4, R4); go(list1[A2:], i)
        else: fill(B6 + 2 * R6, R6); go(list1[A3:], i)
    go(list2, None); return S8(M[FCO:FCO + 2])

# ---- the images and TensorFlow Lite's answers ----
if imgs.isdigit():
    g = np.random.default_rng(7); n = int(imgs); X = g.integers(-128, 128, (n, 96, 96, 3))
    for i in range(1, n): X[i] = np.clip(g.normal(0, 70, (12, 12, 3)).repeat(8, 0).repeat(8, 1) + g.normal(0, 15, (96, 96, 3)), -128, 127)
else: X = np.load(imgs).astype(np.int64)
it = Interpreter(model, experimental_op_resolver_type=OpResolverType.BUILTIN_REF, experimental_preserve_all_tensors=True); it.allocate_tensors()
sm = [o for o in it._get_ops_details() if o['op_name'] == 'SOFTMAX'][0]; ins = float(it._get_tensor_details(sm['inputs'][0], 0)['quantization'][0])
Y = []; bad = 0
for x in X:
    it.set_tensor(it.get_input_details()[0]['index'], x[None].astype(np.int8)); it.invoke()
    f = it.get_tensor(sm['inputs'][0])[0].astype(int); Y.append(it.get_tensor(it.get_output_details()[0]['index'])[0].copy()); bad += int((whole_run(x) != f).sum())
print(f'model: {len(X)} images, {bad} of {2 * len(X)} outputs before softmax differ from TensorFlow Lite; answers {np.array(Y).tolist()[:12]}'); assert bad == 0

# ---- files ----
W = struct.unpack('<16384I', mem); put(0xFFF0, bytes(4)); os.makedirs(out, exist_ok=True)
hx = lambda p: '\n'.join('%04x%08x' % (a, v) for a, v in p) + '\n'
open(f'{out}/load.hex', 'w').write(hx([(4 * i, W[i]) for i in np.flatnonzero(used)]))
xs = [(a + 4 * h, struct.unpack_from('<I', bytes(d), 4 * h)[0]) for x in X for i in range(12) for a, d in strip(x, i) for h in (0, 1)]
open(f'{out}/x.hex', 'w').write(hx(xs))
open(f'{out}/want.hex', 'w').write('\n'.join('%02x%02x' % (y[1] & 255, y[0] & 255) for y in np.array(Y).astype(int)) + '\n')
fr, ex = math.frexp(ins * (1 << 26)); mu = round(fr * (1 << 31)); mu, ex = (mu // 2, ex + 1) if mu == 1 << 31 else (mu, ex)
c = dict(L7=L7, LIST0=LIST0, LIST1=LIST1, LIST2=LIST2, PICK=PICK, XA=XA, XS=XS, B0=B0, R0=R0, B4=B4, R4=R4, B6=B6, R6=R6, PAD2=r2(2), R2=R2, A1=A1, A2=A2, A3=A3, N1=N1, FCO=FCO,
         SM_MULT=mu, SM_SHIFT=ex, SM_DIFF_MIN=f'(-{31 * (1 << 26) // (1 << ex)})', W0=c0['w'], NEW=NEW, XJ=XJ, N0=N0, D0=list0[2][0], D5=list0[2][5], D6=list0[2][6], P0=c0['p'])
arr = lambda d: '{' + ', '.join(hex(v & 0xFFFFFFFF) for v in d) + '}'
open(f'{out}/vww_gen.h', 'w').write(''.join(f'#define {k} {v}\n' for k, v in c.items()) + f'#define KEPT_BACK {arr(list0[0])}\n#define TWICE {arr(list0[1])}\n#define KEEP {arr([list0[-1][0] | 4, *list0[-1][1:]])}\n')
macs = sum(l['W'].size * h * h for l, h in zip(CV, [48] * 3 + [24] * 4 + [12] * 4 + [6] * 12 + [3] * 4 + [1]))
print(f'to load once: {4 * int(used.sum())} bytes; multiplications per image: {macs}')
