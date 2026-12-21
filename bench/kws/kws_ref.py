#!/usr/bin/env python3
"""MLPerf Tiny keyword spotting (DS-CNN, INT8) as plain integer arithmetic.

Two uses:
  kws_ref.py check <model.tflite> [n]      bit-exact check of this integer
      model against TFLite's *reference* kernels (BUILTIN_REF: the same
      integer arithmetic TFLite Micro runs on microcontrollers) on n random
      inputs, every intermediate tensor compared.
  kws_ref.py export <model.tflite> <out.h>  write the C header the core's
      kernels use: weights, folded biases, per-channel multipliers/shifts.

The arithmetic is TFLite's integer reference:
  acc  = sum (x - x_zp) * w  + bias          (weights are symmetric: w_zp = 0)
  y    = MultiplyByQuantizedMultiplier(acc, M, shift) + y_zp, clamped
  M, shift: the real scale in_scale * w_scale / out_scale as a Q31 multiplier
  and a power-of-two shift (QuantizeMultiplier); per output channel.
For the C kernels the input zero point is folded into the bias:
  sum (x - x_zp) * w = sum x * w - x_zp * sum w.
"""
import sys
import numpy as np

I32 = np.int64  # wide enough for every intermediate


def quantize_multiplier(real):
    """TFLite QuantizeMultiplier: real = M * 2^(shift - 31), M in [2^30, 2^31)."""
    if real == 0:
        return 0, 0
    m, e = np.frexp(real)                 # real = m * 2^e, m in [0.5, 1)
    q = int(np.round(m * (1 << 31)))
    if q == (1 << 31):
        q //= 2
        e += 1
    return q, int(e)


def srdhm(a, b):
    """gemmlowp SaturatingRoundingDoublingHighMul for int32 a, b (arrays)."""
    a = np.asarray(a, dtype=I32)
    ab = a * b
    nudge = np.where(ab >= 0, 1 << 30, 1 - (1 << 30))
    r = (ab + nudge)
    # Integer division truncating toward zero by 2^31.
    q = np.where(r >= 0, r >> 31, -((-r) >> 31))
    sat = (a == -(1 << 31)) & (b == -(1 << 31))
    return np.where(sat, (1 << 31) - 1, q)


def rdbypot(x, exponent):
    """gemmlowp RoundingDivideByPOT."""
    x = np.asarray(x, dtype=I32)
    if exponent == 0:
        return x
    mask = (1 << exponent) - 1
    remainder = x & mask
    threshold = (mask >> 1) + (x < 0)
    return (x >> exponent) + (remainder > threshold)


def mbqm(x, mult, shift):
    """MultiplyByQuantizedMultiplier (TFLite reference, double rounding)."""
    left = max(shift, 0)
    right = max(-shift, 0)
    return rdbypot(srdhm(np.asarray(x, dtype=I32) * (1 << left), mult), right)


def mbqm_single(x, mult, shift):
    """Single-rounding MultiplyByQuantizedMultiplier: one rounding of the
    exact product, x * M / 2^(31 - shift), half rounded up. In the
    TensorFlow build used here (2.22), the int8 fully-connected reference
    kernel rounds this way, while convolutions and depthwise convolutions
    use gemmlowp's two-step rounding (mbqm). Found 2026-12-21 by testing
    each layer in isolation on TFLite's own inputs: that combination, with
    the float32 multiplier, gives zero mismatches in every layer."""
    total = 31 - shift
    v = np.asarray(x, dtype=object) * mult
    return np.asarray([(int(e) + (1 << (total - 1))) >> total for e in np.ravel(v)], dtype=I32).reshape(np.shape(x))


def requant(acc, mults, shifts, zp, lo, hi, single=False):
    out = np.empty_like(acc)
    for c in range(acc.shape[-1]):
        out[..., c] = (mbqm_single if single else mbqm)(acc[..., c], mults[c], shifts[c])
    return np.clip(out + zp, lo, hi)


def pad_same(n, k, s):
    out = -(-n // s)
    total = max((out - 1) * s + k - n, 0)
    return out, total // 2


def conv2d(x, w, b, xzp, mults, shifts, yzp, stride, lo, hi):
    """x [H,W,Cin] int, w [Cout,KH,KW,Cin], SAME padding with x_zp (TFLite
    pads with the zero point, i.e. contributes 0 after the offset)."""
    H, W, C = x.shape
    Co, KH, KW, _ = w.shape
    OH, ph = pad_same(H, KH, stride)
    OW, pw = pad_same(W, KW, stride)
    xo = x.astype(I32) - xzp
    acc = np.zeros((OH, OW, Co), dtype=I32)
    for oy in range(OH):
        for ox in range(OW):
            for ky in range(KH):
                iy = oy * stride - ph + ky
                if iy < 0 or iy >= H:
                    continue
                for kx in range(KW):
                    ix = ox * stride - pw + kx
                    if ix < 0 or ix >= W:
                        continue
                    acc[oy, ox] += w[:, ky, kx, :].astype(I32) @ xo[iy, ix]
    acc += b.astype(I32)
    return requant(acc, mults, shifts, yzp, lo, hi)


def dwconv(x, w, b, xzp, mults, shifts, yzp, lo, hi):
    """Depthwise 3x3 stride 1 SAME, depth multiplier 1: w [1,KH,KW,C]."""
    H, W, C = x.shape
    _, KH, KW, _ = w.shape
    _, ph = pad_same(H, KH, 1)
    _, pw = pad_same(W, KW, 1)
    xo = x.astype(I32) - xzp
    acc = np.zeros((H, W, C), dtype=I32)
    for oy in range(H):
        for ox in range(W):
            for ky in range(KH):
                iy = oy - ph + ky
                if iy < 0 or iy >= H:
                    continue
                for kx in range(KW):
                    ix = ox - pw + kx
                    if ix < 0 or ix >= W:
                        continue
                    acc[oy, ox] += w[0, ky, kx, :].astype(I32) * xo[iy, ix]
    acc += b.astype(I32)
    return requant(acc, mults, shifts, yzp, lo, hi)


def avgpool_all(x, lo, hi):
    """Average over the whole H x W window (TFLite int8 reference rounding)."""
    H, W, C = x.shape
    n = H * W
    s = x.astype(I32).reshape(n, C).sum(axis=0)
    avg = np.where(s > 0, (s + n // 2) // n, -((-s + n // 2) // n))
    return np.clip(avg, lo, hi)


class Model:
    """The DS-CNN's integer parameters, read from the .tflite file."""

    def __init__(self, path):
        import tensorflow as tf
        self.tf = tf
        self.it = tf.lite.Interpreter(
            model_path=path,
            experimental_op_resolver_type=tf.lite.experimental.OpResolverType.BUILTIN_REF,
            experimental_preserve_all_tensors=True)
        self.it.allocate_tensors()
        td = {t['index']: t for t in self.it.get_tensor_details()}
        self.layers = []
        for op in self.it._get_ops_details():
            name = op['op_name']
            if name in ('RESHAPE', 'DELEGATE'):
                continue
            ins = [td[i] for i in op['inputs'] if i >= 0]
            out = td[op['outputs'][0]]
            L = {'op': name, 'in': ins[0], 'out': out, 'out_index': out['index']}
            xs, xzp = ins[0]['quantization']
            ys, yzp = out['quantization']
            L.update(xzp=int(xzp), yzp=int(yzp), xs=xs, ys=ys)
            if name in ('CONV_2D', 'DEPTHWISE_CONV_2D', 'FULLY_CONNECTED'):
                w = self.it.get_tensor(ins[1]['index']).astype(np.int64)
                b = self.it.get_tensor(ins[2]['index']).astype(np.int64)
                ws = ins[1]['quantization_parameters']['scales']
                n_out = b.shape[0]
                if len(ws) == 1:
                    ws = np.full(n_out, ws[0])
                # The multiplier: input_scale * filter_scale / output_scale in
                # double precision, as TFLite computes it. The scales are
                # float32 NumPy values, and NumPy 2 keeps python_float *
                # np.float32 in float32, so each must be converted with
                # float() first: in float32 the multiplier can be ~30 LSBs
                # off, which flips rounding at exact ties (found 2026-12-21).
                q = [quantize_multiplier(float(xs) * float(ws[c]) / float(ys)) for c in range(n_out)]
                L.update(w=w, b=b, mults=[m for m, _ in q], shifts=[s for _, s in q])
            self.layers.append(L)
        d = self.it.get_input_details()[0]
        self.in_index = d['index']

    def tflite(self, x):
        self.it.set_tensor(self.in_index, x.reshape(1, 49, 10, 1).astype(np.int8))
        self.it.invoke()
        return [self.it.get_tensor(L['out_index']).astype(np.int64).reshape(-1) for L in self.layers]

    def ours(self, x, relu_lo):
        """The integer pipeline; relu_lo[i] is layer i's lower clamp."""
        outs = []
        a = x.reshape(49, 10, 1).astype(np.int64)
        for i, L in enumerate(self.layers):
            lo, hi = relu_lo[i], 127
            if L['op'] == 'CONV_2D':
                stride = 2 if L['w'].shape[1] > 1 else 1
                a = conv2d(a, L['w'], L['b'], L['xzp'], L['mults'], L['shifts'], L['yzp'], stride, lo, hi)
            elif L['op'] == 'DEPTHWISE_CONV_2D':
                a = dwconv(a, L['w'], L['b'], L['xzp'], L['mults'], L['shifts'], L['yzp'], lo, hi)
            elif L['op'] == 'AVERAGE_POOL_2D':
                a = avgpool_all(a, lo, hi).reshape(1, 1, -1)
            elif L['op'] == 'FULLY_CONNECTED':
                v = a.reshape(-1) - L['xzp']
                acc = L['w'] @ v + L['b']
                a = requant(acc.reshape(1, -1), L['mults'], L['shifts'], L['yzp'], lo, hi, single=True).reshape(1, 1, -1)
            elif L['op'] == 'SOFTMAX':
                a = softmax_int8(a.reshape(-1), L).reshape(1, 1, -1)
            outs.append(a.reshape(-1))
        return outs


# ---- int8 softmax: TFLite's reference kernel (gemmlowp fixed point) ----
INT32_MAX, INT32_MIN = (1 << 31) - 1, -(1 << 31)


def _srdhm(a, b):
    if a == INT32_MIN and b == INT32_MIN:
        return INT32_MAX
    ab = a * b
    nudge = (1 << 30) if ab >= 0 else (1 - (1 << 30))
    v = ab + nudge
    return v >> 31 if v >= 0 else -((-v) >> 31)


def _rdbypot(x, e):
    if e == 0:
        return x
    mask = (1 << e) - 1
    rem = x & mask
    thr = (mask >> 1) + (1 if x < 0 else 0)
    return (x >> e) + (1 if rem > thr else 0)


def _mul_pot(x, e):
    """SaturatingRoundingMultiplyByPOT<e>."""
    if e > 0:
        return max(INT32_MIN, min(INT32_MAX, x << e))
    return _rdbypot(x, -e)


def _exp_quarter(a):
    """exp_on_interval_between_negative_one_quarter_and_0_excl, Q0.31."""
    const_term, one_third = 1895147668, 715827883
    x = a + (1 << 28)                       # + 1/8
    x2 = _srdhm(x, x)
    x3 = _srdhm(x2, x)
    x4 = _srdhm(x2, x2)
    x4_4 = _mul_pot(x4, -2)
    poly = _mul_pot(_srdhm(x4_4 + x3, one_third) + x2, -1)
    return const_term + _srdhm(const_term, x + poly)


def _exp_neg(a):
    """exp_on_negative_values for FixedPoint<int32, 5> input -> Q0.31."""
    frac = 26
    quarter = 1 << 24
    a_mod = (a & (quarter - 1)) - quarter
    result = _exp_quarter(_mul_pot(a_mod, 5))
    remainder = a_mod - a
    for exponent, mult in ((-2, 1672461947), (-1, 1302514674), (0, 790015084), (1, 290630308),
                           (2, 39332535), (3, 720401), (4, 242)):
        if remainder & (1 << (frac + exponent)):
            result = _srdhm(result, mult)
    return INT32_MAX if a == 0 else result


def _one_over_one_plus_x(a):
    """one_over_one_plus_x_for_x_in_0_1: Q0.31 in, Q0.31 out."""
    s = a + INT32_MAX
    half_den = (s + (1 if s >= 0 else -1)) // 2 if s >= 0 else -((-s + 1) // 2)
    x = 1515870810 + _srdhm(half_den, -1010580540)       # Q2.29
    one_f2 = 1 << 29
    for _ in range(3):
        hx = _srdhm(half_den, x)                          # Q2
        one_minus = one_f2 - hx
        x = x + _mul_pot(_srdhm(x, one_minus), 2)         # Q4 -> Q2
    return _mul_pot(x, 1)                                 # ExactMulByPot<-1> then Rescale<0>


def softmax_params(input_scale, beta=1.0):
    """PreprocessSoftmaxScaling + CalculateInputRadius (5 integer bits)."""
    real = min(beta * input_scale * (1 << 26), (1 << 31) - 1.0)
    mult, shift = quantize_multiplier(real)
    radius = int(np.floor(1.0 * 31 * (1 << 26) / (1 << shift)))
    return mult, shift, -radius


def softmax_int8(x, L):
    mult, lshift, diff_min = softmax_params(float(L['xs']))
    x = [int(v) for v in x]
    mx = max(x)
    sum_exps = 0                                          # Q12.19
    for v in x:
        d = v - mx
        if d >= diff_min:
            sum_exps += _rdbypot(_exp_neg(_srdhm(d * (1 << lshift), mult)), 12)
    headroom = 32 - sum_exps.bit_length()                 # CountLeadingZeros
    bits_over_unit = 12 - headroom
    shifted_minus_one = ((sum_exps << headroom) - (1 << 31)) & 0xFFFFFFFF
    if shifted_minus_one >= 1 << 31:
        shifted_minus_one -= 1 << 32
    scale = _one_over_one_plus_x(shifted_minus_one)
    out = []
    for v in x:
        d = v - mx
        if d >= diff_min:
            e = _exp_neg(_srdhm(d * (1 << lshift), mult))
            u = _rdbypot(_srdhm(scale, e), bits_over_unit + 31 - 8)
            out.append(max(-128, min(127, u - 128)))
        else:
            out.append(-128)
    return np.asarray(out, dtype=I32)


def export_header(m, path, n_tests):
    """The C kernels' parameters (bench/kws/kws.c) and n_tests self-check
    vectors: random inputs with TFLite's outputs."""
    L = m.layers
    out = ["// Generated by kws_ref.py export from MLPerf Tiny's kws_ref_model.tflite:",
           "// do not edit. Layouts: conv1 [oc][ky*4+kx]; depthwise [ky*3+kx][c];",
           "// pointwise and fc [oc][ic]. Pointwise/fc biases have the input zero",
           "// point folded in (b - x_zp * sum(w)); conv1/depthwise do not.",
           "#include <stdint.h>"]
    def arr(ctype, name, v):
        v = [int(e) for e in np.ravel(v)]
        out.append(f"static const {ctype} {name}[{len(v)}] = {{")
        for i in range(0, len(v), 16):
            out.append("  " + ", ".join(str(e) for e in v[i:i + 16]) + ",")
        out.append("};")
    def zps(tag, Li):
        out.append(f"#define {tag}_XZP {Li['xzp']}")
        out.append(f"#define {tag}_YZP {Li['yzp']}")
    c1 = L[0]
    zps('C1', c1)
    arr('int8_t', 'c1_w', c1['w'].reshape(64, 40))
    arr('int32_t', 'c1_b', c1['b'])
    arr('int32_t', 'c1_m', c1['mults']); arr('int8_t', 'c1_s', c1['shifts'])
    for k in range(4):
        dw, pw = L[1 + 2 * k], L[2 + 2 * k]
        zps(f'DW{k}', dw); zps(f'PW{k}', pw)
        arr('int8_t', f'dw{k}_w', dw['w'].reshape(9, 64))
        arr('int32_t', f'dw{k}_b', dw['b'])
        arr('int32_t', f'dw{k}_m', dw['mults']); arr('int8_t', f'dw{k}_s', dw['shifts'])
        w = pw['w'].reshape(64, 64)
        arr('int8_t', f'pw{k}_w', w)
        arr('int32_t', f'pw{k}_b', pw['b'] - pw['xzp'] * w.sum(axis=1))
        arr('int32_t', f'pw{k}_m', pw['mults']); arr('int8_t', f'pw{k}_s', pw['shifts'])
    fc = L[10]
    zps('FC', fc)
    w = fc['w'].reshape(12, 64)
    arr('int8_t', 'fc_w', w)
    arr('int32_t', 'fc_b', fc['b'] - fc['xzp'] * w.sum(axis=1))
    out.append(f"#define FC_M {fc['mults'][0]}")
    out.append(f"#define FC_S {fc['shifts'][0]}")
    sm_mult, sm_shift, sm_diff_min = softmax_params(float(L[11]['xs']))
    out.append(f"#define SM_MULT {sm_mult}")
    out.append(f"#define SM_SHIFT {sm_shift}")
    out.append(f"#define SM_DIFF_MIN ({sm_diff_min})")
    rng = np.random.default_rng(5)
    xs, ys = [], []
    for _ in range(n_tests):
        x = rng.integers(-128, 128, size=490)
        xs.append(x); ys.append(m.tflite(x)[-1])
    out.append(f"#define N_TESTS {n_tests}")
    arr('int8_t', 'test_x', np.array(xs))
    arr('int8_t', 'test_y', np.array(ys))
    open(path, 'w').write("\n".join(out) + "\n")
    print(f"{path}: written ({n_tests} self-check vectors)")


def main():
    cmd, path = sys.argv[1], sys.argv[2]
    m = Model(path)
    # Lower clamps: ReLU layers clamp at the output zero point, others at -128.
    relu_lo = [L['yzp'] if L['op'] in ('CONV_2D', 'DEPTHWISE_CONV_2D') else -128 for L in m.layers]
    if cmd == 'export':
        export_header(m, sys.argv[3], int(sys.argv[4]) if len(sys.argv) > 4 else 4)
        return
    if cmd == 'vectors':
        # n random inputs and TFLite's outputs, for the host build of kws.c.
        n = int(sys.argv[4])
        rng = np.random.default_rng(int(sys.argv[5]) if len(sys.argv) > 5 else 11)
        with open(sys.argv[3], 'wb') as f:
            for _ in range(n):
                x = rng.integers(-128, 128, size=490)
                y = m.tflite(x)[-1]
                f.write(x.astype(np.int8).tobytes() + y.astype(np.int8).tobytes())
        print(f"{sys.argv[3]}: {n} vectors")
        return
    if cmd == 'check':
        n = int(sys.argv[3]) if len(sys.argv) > 3 else 20
        rng = np.random.default_rng(1)
        bad = {}
        for t in range(n):
            x = rng.integers(-128, 128, size=490)
            ref = m.tflite(x)
            got = m.ours(x, relu_lo)
            for i, (r, g) in enumerate(zip(ref, got)):
                if not np.array_equal(r, g):
                    bad.setdefault(i, 0)
                    bad[i] += 1
        for i, L in enumerate(m.layers):
            status = 'MISMATCH in %d/%d' % (bad[i], n) if i in bad else 'exact'
            print(f"layer {i:2d} {L['op']:18s} {status}")
        print("ALL EXACT" if not bad else "DIFFERENCES")


if __name__ == '__main__':
    main()
