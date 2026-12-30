#!/usr/bin/env python3
"""MLPerf Tiny anomaly detection (ad01_int8.tflite, from mlcommons/tiny) for the core, in pieces that fit
its 48KB data memory.    ad_model.py <model.tflite> <out dir> [n inputs]
Writes load<i>.hex (what the host loads before piece i), in.hex and want.hex (inputs, TFLite's outputs).
Needs ai-edge-litert. The arithmetic is TFLite's: one rounding, as ../kws/kws_ref.py."""
import os, struct, sys
import numpy as np
from ai_edge_litert.interpreter import Interpreter, OpResolverType
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '../kws'))
os.environ.setdefault('TF_CPP_MIN_LOG_LEVEL', '3')
path, out, n = sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 2

def quantize_multiplier(real):          # as kws_ref.py
    m, e = np.frexp(real); q = int(round(m * (1 << 31)))
    if q == 1 << 31: q //= 2; e += 1
    return q, int(e)

it = Interpreter(path, experimental_op_resolver_type=OpResolverType.BUILTIN_REF); it.allocate_tensors()
T = {t['index']: t for t in it.get_tensor_details()}; L = []
for op in it._get_ops_details():
    assert op['op_name'] == 'FULLY_CONNECTED'
    x, w, b = op['inputs']; y = op['outputs'][0]
    q = lambda i: (float(np.float32(T[i]['quantization_parameters']['scales'][0])), int(T[i]['quantization_parameters']['zero_points'][0]))
    m, s = quantize_multiplier(q(x)[0] * q(w)[0] / q(y)[0])
    W, B = it.get_tensor(w).astype(np.int64), it.get_tensor(b).astype(np.int64)
    L.append(dict(w=W, b=B - q(x)[1] * W.sum(1), m=m, s=s, zp=q(y)[1]))

def run(x):
    for l in L:
        t = 31 - l['s']; a = l['w'] @ x + l['b']; assert abs(a).max() < 1 << 31
        x = np.array([min(127, max(-128, ((int(v) * l['m'] + (1 << (t - 1))) >> t) + l['zp'])) for v in a])
    return x
rng = np.random.default_rng(1); X = []; Y = []
for i in range(200):
    x = np.clip(rng.normal(rng.integers(0, 90), rng.integers(1, 60), 640), -128, 127).astype(np.int8) if i % 4 else rng.integers(-128, 128, 640).astype(np.int8)
    it.set_tensor(it.get_input_details()[0]['index'], x[None]); it.invoke(); y = it.get_tensor(it.get_output_details()[0]['index'])[0]
    assert (run(x.astype(np.int64)) == y).all(), i
    if i < n: X.append(x); Y.append(y)
print('200 inputs: this arithmetic equals TFLite, every output')

# Pieces: header of 8 words per step at 0x100, then biases and weights. Activations alternate between A and B.
CAP, A, B = 0xAC00, 0xB000, 0xB300
pieces, cur, use = [], [], 0x200; src, dst = A, B
for l in L:
    o = 0; no, ni = l['w'].shape
    while o < no:
        k = min(no - o, ((CAP - use) // (ni + 4)) & ~7)
        if k < 8: pieces.append(cur); cur, use = [], 0x200; continue
        cur.append((l, o, k, use, src, dst)); use += k * (ni + 4); use = (use + 7) & ~7; o += k
    src, dst = dst, src
pieces.append(cur); total = 0
for i, p in enumerate(pieces):
    mem = bytearray(max(at + k * (l['w'].shape[1] + 4) for l, o, k, at, s, d in p) - 0x100)
    for j, (l, o, k, at, s, d) in enumerate(p):
        ni = l['w'].shape[1]; struct.pack_into('<8I', mem, 32 * j, ni, k, at, s, d + o, l['m'], -l['s'], (l['zp'] & 0xFFFFFFFF))
        assert l['s'] <= 0
        struct.pack_into(f'<{k}i', mem, at - 0x100, *[int(v) for v in l['b'][o:o + k]])
        mem[at - 0x100 + 4 * k:at - 0x100 + 4 * k + k * ni] = l['w'][o:o + k].astype(np.int8).tobytes()
    mem += bytes(-len(mem) % 4); total += len(mem)
    open(f'{out}/load{i}.hex', 'w').write('\n'.join('%08x' % v for v in struct.unpack(f'<{len(mem) // 4}I', mem)) + '\n')
for f, v in (('in', X), ('want', Y)):
    open(f'{out}/{f}.hex', 'w').write('\n'.join('%08x' % w for a in v for w in struct.unpack('<160I', a.tobytes())) + '\n')
print(f'{len(pieces)} pieces, {total} bytes to load per inference, {sum(l["w"].size for l in L)} multiplications')
