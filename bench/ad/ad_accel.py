#!/usr/bin/env python3
"""The same network for the accelerator, 8 inputs at a time.    ad_accel.py <model.tflite> <out dir>
Rows longer than 64 bytes take several descriptors that pass on their sums (rtl/nn_accel.sv). Data lies in
blocks of 64 channels: [block][input][64]. Memory (bytes): weights 0-0x7FFF; 0x8000 sums, 0x8600 and 0x8A00
the inner layers' data, 0x8E00 parameters; 0xA000 the network's input and output, 0xB400 descriptors.
Writes aload<i>.hex (the host loads it at 0 before piece i), ain.hex and awant.hex (blocks as above)."""
import os, struct, sys
import numpy as np
sys.argv = [sys.argv[0], sys.argv[1], sys.argv[2], '8']
from ad_model import L, X, Y, out
SUMS, IN1, IN2, PAR, IO, DESC, ACC = 0x8000, 0x8600, 0x8A00, 0x8E00, 0xA000, 0xB400, 8
ops = []                                            # one per 64 outputs (or 8) and 64 inputs
for n, l in enumerate(L):
    no, ni = l['w'].shape; src = IO if n == 0 else (IN1, IN2)[n % 2]; dst = IO if n == len(L) - 1 else (IN1, IN2)[(n + 1) % 2]
    for o in range(0, no, 64):
        for i in range(0, ni, 64): ops.append((n, o, min(64, no - o), i, min(64, ni - i), src + 8 * i, dst + 8 * o))
pieces, cur, w, p = [], [], 0, PAR
def close():
    global cur, w, p
    pieces.append(cur); cur, w, p = [], 0, PAR
for n, o, oc, i, k, a, b in ops:
    l = L[n]; ni = l['w'].shape[1]; first, last = i == 0, i + k == ni
    need = 8 * oc if first or last else 0
    if w + oc * k > 0x8000 or p + need > IO or len(cur) == 48: close()   # sums stay in place from piece to piece
    pr = 0
    if need:
        pr = p; p += need
    cur.append((n, o, oc, i, k, a, b, first, last, w, pr)); w += oc * k
close(); load = 0
for q, c in enumerate(pieces):
    top = DESC + 32 * len(c); mem = bytearray(top); used = np.zeros(top // 4, bool)
    def put(at, b): mem[at:at + len(b)] = b; used[at // 4:(at + len(b) + 3) // 4] = True
    for j, (n, o, oc, i, k, a, b, first, last, st, pr) in enumerate(c):
        l = L[n]; assert 0 <= -l['s'] <= 15 and abs(l['b']).max() < 1 << 23
        put(DESC + 32 * j, struct.pack('<8I', 1 << 1 | (j == len(c) - 1) << 2 | (k // 4 - 1) << 4 | (oc // 8 - 1) << 8 | (l['zp'] & 255) << 16
            | (not first) << 24 | (not last) << 25, a, st, b, SUMS, 8 | oc << 16, 0, pr))
        put(st, l['w'][o:o + oc, i:i + k].astype(np.int8).tobytes())
        if first or last:
            put(pr, b''.join(struct.pack('<Ii', (int(v) & 0xFFFFFF) | -l['s'] << 24, l['m']) for v in l['b'][o:o + oc]))
    words = struct.unpack(f'<{top // 4}I', mem)
    # address and data of the words the host has to write
    open(f'{out}/aload{q}.hex', 'w').write('\n'.join('%04x%08x' % (4 * x, words[x]) for x in np.flatnonzero(used)) + '\n'); load += 4 * int(used.sum())
blk = lambda v: np.stack(v).astype(np.int8).reshape(8, 10, 64).transpose(1, 0, 2).tobytes()
for f, v in (('ain', X), ('awant', Y)): open(f'{out}/{f}.hex', 'w').write('\n'.join('%08x' % x for x in struct.unpack('<1280I', blk(v))) + '\n')
print(f'accelerator: {len(ops)} operations in {len(pieces)} pieces, {load} bytes to load per 8 inputs')
