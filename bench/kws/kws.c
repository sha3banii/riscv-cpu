// MLPerf Tiny keyword spotting (DS-CNN, INT8) for our RV32IM core: TFLite's
// integer arithmetic exactly (bench/kws/kws_ref.py documents and checks
// every rounding rule), with the parameters in kws_model.h.
//
//   input  int8 [49][10] (MFCC features, quantized)
//   conv1  10x4 stride 2, 64 filters -> [25][5][64]
//   4 x { depthwise 3x3, pointwise 1x1 64 -> 64 }
//   average pool -> [64], fully connected -> [12], softmax -> [12]
// Activations are NHWC (pixel-major, channels contiguous), as in TFLite.
//
// Builds:
//   host (-DHOST): kws_host <vectors.bin>: compares every output with TFLite's
//     (records of 490 input bytes + 12 output bytes from kws_ref.py vectors).
//   core: runs N_TESTS self-check vectors, stores the number of mismatching
//     outputs at data-memory 0xFFC0 and the halt word (pass/fail) at 0xFFF8.
#include <stdint.h>
#ifndef KWS_MODEL
#define KWS_MODEL "kws_model.h"
#endif
#include KWS_MODEL

#define NPIX (25 * 5)
#define NCH  64

static inline int32_t srdhm(int32_t a, int32_t b) {
    if (a == INT32_MIN && b == INT32_MIN) return INT32_MAX;
    int64_t ab = (int64_t)a * b;
    int64_t v = ab + (ab >= 0 ? (1 << 30) : (1 - (1 << 30)));
    return (int32_t)(v >= 0 ? (v >> 31) : -((-v) >> 31));
}

static inline int32_t rdbypot(int32_t x, int e) {
    if (e == 0) return x;
    int32_t mask = (int32_t)((1u << e) - 1);
    int32_t rem = x & mask;
    int32_t thr = (mask >> 1) + (x < 0);
    return (x >> e) + (rem > thr);
}

// Two-step rounding (gemmlowp): convolutions and depthwise convolutions.
static inline int32_t mbqm(int32_t x, int32_t m, int shift) {
    int left = shift > 0 ? shift : 0, right = shift > 0 ? 0 : -shift;
    return rdbypot(srdhm(x * (1 << left), m), right);
}

// Single rounding: the fully-connected layer.
static inline int32_t mbqm_single(int32_t x, int32_t m, int shift) {
    int total = 31 - shift;
    int64_t v = (int64_t)x * m + ((int64_t)1 << (total - 1));
    return (int32_t)(v >> total);
}

static inline int8_t clamp8(int32_t v) {
    return (int8_t)(v < -128 ? -128 : v > 127 ? 127 : v);
}

static int8_t act_a[NPIX * NCH], act_b[NPIX * NCH];

static void conv1(const int8_t *x, int8_t *y) {
    for (int oy = 0; oy < 25; oy++)
        for (int ox = 0; ox < 5; ox++)
            for (int oc = 0; oc < NCH; oc++) {
                int32_t acc = 0;
                const int8_t *w = &c1_w[oc * 40];
                for (int ky = 0; ky < 10; ky++) {
                    int iy = oy * 2 - 4 + ky;
                    if (iy < 0 || iy >= 49) continue;
                    for (int kx = 0; kx < 4; kx++) {
                        int ix = ox * 2 - 1 + kx;
                        if (ix < 0 || ix >= 10) continue;
                        acc += (x[iy * 10 + ix] - C1_XZP) * w[ky * 4 + kx];
                    }
                }
                acc += c1_b[oc];
                y[(oy * 5 + ox) * NCH + oc] = clamp8(mbqm(acc, c1_m[oc], c1_s[oc]) + C1_YZP);
            }
}

static void dwconv(const int8_t *x, int8_t *y, const int8_t *w, const int32_t *b,
                   const int32_t *m, const int8_t *s, int xzp, int yzp) {
    for (int oy = 0; oy < 25; oy++)
        for (int ox = 0; ox < 5; ox++)
            for (int c = 0; c < NCH; c++) {
                int32_t acc = 0;
                for (int ky = 0; ky < 3; ky++) {
                    int iy = oy - 1 + ky;
                    if (iy < 0 || iy >= 25) continue;
                    for (int kx = 0; kx < 3; kx++) {
                        int ix = ox - 1 + kx;
                        if (ix < 0 || ix >= 5) continue;
                        acc += (x[(iy * 5 + ix) * NCH + c] - xzp) * w[(ky * 3 + kx) * NCH + c];
                    }
                }
                acc += b[c];
                y[(oy * 5 + ox) * NCH + c] = clamp8(mbqm(acc, m[c], s[c]) + yzp);
            }
}

// 1x1 convolution: the bias already holds -x_zp * sum(w).
static void pwconv(const int8_t *x, int8_t *y, const int8_t *w, const int32_t *b,
                   const int32_t *m, const int8_t *s, int yzp) {
    for (int p = 0; p < NPIX; p++) {
        const int8_t *xp = &x[p * NCH];
        for (int oc = 0; oc < NCH; oc++) {
            const int8_t *wr = &w[oc * NCH];
            int32_t acc = b[oc];
            for (int ic = 0; ic < NCH; ic++) acc += xp[ic] * wr[ic];
            y[p * NCH + oc] = clamp8(mbqm(acc, m[oc], s[oc]) + yzp);
        }
    }
}

static void avgpool(const int8_t *x, int8_t *y) {
    for (int c = 0; c < NCH; c++) {
        int32_t sum = 0;
        for (int p = 0; p < NPIX; p++) sum += x[p * NCH + c];
        int32_t avg = sum > 0 ? (sum + NPIX / 2) / NPIX : -((-sum + NPIX / 2) / NPIX);
        y[c] = clamp8(avg);
    }
}

static void fc(const int8_t *x, int8_t *y) {
    for (int o = 0; o < 12; o++) {
        int32_t acc = fc_b[o];
        for (int i = 0; i < NCH; i++) acc += x[i] * fc_w[o * NCH + i];
        y[o] = clamp8(mbqm_single(acc, FC_M, FC_S) + FC_YZP);
    }
}

// ---- softmax: TFLite's integer reference (gemmlowp fixed point) ----
static inline int32_t mul_pot(int32_t x, int e) {   // SaturatingRoundingMultiplyByPOT
    if (e > 0) {
        int64_t v = (int64_t)x << e;
        return v > INT32_MAX ? INT32_MAX : v < INT32_MIN ? INT32_MIN : (int32_t)v;
    }
    return rdbypot(x, -e);
}

static int32_t exp_quarter(int32_t a) {
    const int32_t c = 1895147668, third = 715827883;
    int32_t x = a + (1 << 28);
    int32_t x2 = srdhm(x, x), x3 = srdhm(x2, x), x4 = srdhm(x2, x2);
    int32_t poly = mul_pot(srdhm(mul_pot(x4, -2) + x3, third) + x2, -1);
    return c + srdhm(c, x + poly);
}

static int32_t exp_neg(int32_t a) {                  // input Q5.26, output Q0.31
    static const int32_t mult[7] = {1672461947, 1302514674, 790015084, 290630308, 39332535, 720401, 242};
    const int32_t quarter = 1 << 24;
    int32_t a_mod = (a & (quarter - 1)) - quarter;
    int32_t r = exp_quarter(mul_pot(a_mod, 5));
    int32_t rem = a_mod - a;
    for (int k = 0; k < 7; k++)
        if (rem & (1 << (24 + k))) r = srdhm(r, mult[k]);
    return a == 0 ? INT32_MAX : r;
}

static int32_t one_over_one_plus_x(int32_t a) {
    int64_t s = (int64_t)a + INT32_MAX;
    int32_t half = (int32_t)(s >= 0 ? (s + 1) / 2 : -((-s + 1) / 2));
    int32_t x = 1515870810 + srdhm(half, -1010580540);
    for (int i = 0; i < 3; i++) {
        int32_t om = (1 << 29) - srdhm(half, x);
        x = x + mul_pot(srdhm(x, om), 2);
    }
    return mul_pot(x, 1);
}

static void softmax(const int8_t *x, int8_t *y) {
    int32_t mx = -128;
    for (int i = 0; i < 12; i++) if (x[i] > mx) mx = x[i];
    int32_t sum = 0;
    for (int i = 0; i < 12; i++) {
        int32_t d = x[i] - mx;
        if (d >= SM_DIFF_MIN) sum += rdbypot(exp_neg(srdhm(d * (1 << SM_SHIFT), SM_MULT)), 12);
    }
    int headroom = __builtin_clz((uint32_t)sum);
    int bits_over_unit = 12 - headroom;
    int32_t scale = one_over_one_plus_x((int32_t)(((uint32_t)sum << headroom) - (1u << 31)));
    for (int i = 0; i < 12; i++) {
        int32_t d = x[i] - mx;
        if (d >= SM_DIFF_MIN) {
            int32_t e = exp_neg(srdhm(d * (1 << SM_SHIFT), SM_MULT));
            y[i] = clamp8(rdbypot(srdhm(scale, e), bits_over_unit + 31 - 8) - 128);
        } else {
            y[i] = -128;
        }
    }
}

void kws_infer(const int8_t *in, int8_t *out) {
    int8_t pooled[NCH], logits[12];
    conv1(in, act_a);
    dwconv(act_a, act_b, dw0_w, dw0_b, dw0_m, dw0_s, DW0_XZP, DW0_YZP);
    pwconv(act_b, act_a, pw0_w, pw0_b, pw0_m, pw0_s, PW0_YZP);
    dwconv(act_a, act_b, dw1_w, dw1_b, dw1_m, dw1_s, DW1_XZP, DW1_YZP);
    pwconv(act_b, act_a, pw1_w, pw1_b, pw1_m, pw1_s, PW1_YZP);
    dwconv(act_a, act_b, dw2_w, dw2_b, dw2_m, dw2_s, DW2_XZP, DW2_YZP);
    pwconv(act_b, act_a, pw2_w, pw2_b, pw2_m, pw2_s, PW2_YZP);
    dwconv(act_a, act_b, dw3_w, dw3_b, dw3_m, dw3_s, DW3_XZP, DW3_YZP);
    pwconv(act_b, act_a, pw3_w, pw3_b, pw3_m, pw3_s, PW3_YZP);
    avgpool(act_a, pooled);
    fc(pooled, logits);
    softmax(logits, out);
}

#ifdef HOST
#include <stdio.h>
int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 2; }
    int8_t rec[490 + 12], y[12];
    long n = 0, bad = 0;
    while (fread(rec, 1, sizeof rec, f) == sizeof rec) {
        kws_infer(rec, y);
        for (int i = 0; i < 12; i++) if (y[i] != rec[490 + i]) { bad++; break; }
        n++;
    }
    printf("%ld vectors, %ld with any output different from TFLite\n", n, bad);
    return bad != 0;
}
#else
#define REPORT ((volatile int32_t *)0x0000FFC0u)
#define HALT   (*(volatile uint32_t *)0x0000FFF8u)
int main(void) {
    int8_t y[12];
    int32_t bad = 0;
    for (int t = 0; t < N_TESTS; t++) {
        kws_infer(&test_x[t * 490], y);
        for (int i = 0; i < 12; i++) bad += (y[i] != test_y[t * 12 + i]);
    }
    REPORT[0] = bad;
    REPORT[1] = N_TESTS;
    HALT = bad ? 0xBAADC0DEu : 0xC001C0DEu;
    for (;;) {}
}
#endif
