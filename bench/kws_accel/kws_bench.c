// Keyword spotting on the chip's core, three ways, in one harness:
//   -DCPU        the existing kernels (../kws/kws.c), unchanged
//   -DCPU_TUNED  the same arithmetic, inner loops rewritten for this pipeline
//   -DACCEL      nn_accel runs the network; the core lays out the input
//                patches and computes the softmax
// tb_kws_accel.sv hands over inputs and collects outputs through the mailbox
// at MBOX and measures the cycles in between.
#define main kws_selftest_main
#include "../kws/kws.c"          // srdhm..softmax, the CPU kernels, parameters
#undef main

#define MB_X    ((const int8_t *)(MBOX + 0u))              // 490 bytes, tb writes
#define MB_Y    ((volatile int8_t *)(MBOX + 0x200u))           // 12 bytes
#define MB_REQ  (*(volatile uint32_t *)(MBOX + 0x300u))        // 1: waiting, 2: input ready
#define MB_MARK (*(volatile uint32_t *)(MBOX + 0x304u))        // progress, for the breakdown
#define MARK(n) (MB_MARK = (n))

#if defined(ACCEL) || defined(CPU_TUNED)
#define ALIGN8 __attribute__((aligned(8)))   // the accelerator's memory accesses
static uint32_t ALIGN8 buf_a[NPIX * NCH / 4], ALIGN8 buf_b[NPIX * NCH / 4];

// conv1's 125 input patches, 10 rows of 4 bytes each, padding included
// (im2col). x must be 2-byte aligned. Input row y holds taps ky = y + 4 - 2*oy
// of every output row oy that sees it. Lays out input rows from..to-1 of -4..53; output row oy is
// complete once row 2*oy + 5 is.
static void conv1_patches(const int8_t *x, uint32_t *p, int from, int to) {
    const uint32_t zp = (uint8_t)C1_XZP;
    for (int y = from; y < to; y++) {
        uint32_t w0, w1, w2, w3, w4;
        if (y >= 0 && y < 49) {
            const uint16_t *h = (const uint16_t *)(x + 10 * y);
            uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
            w0 = zp | a << 8 | b << 24;
            w1 = a >> 8 | b << 8 | c << 24;
            w2 = b >> 8 | c << 8 | d << 24;
            w3 = c >> 8 | d << 8 | e << 24;
            w4 = d >> 8 | e << 8 | zp << 24;
        } else {
            w0 = w1 = w2 = w3 = w4 = zp * 0x01010101u;
        }
        int lo = y > 5 ? (y - 4) >> 1 : 0, hi = (y + 4) >> 1;
        if (hi > 24) hi = 24;
        uint32_t *q = p + y + 4 + 48 * lo;
        for (int oy = lo; oy <= hi; oy++, q += 48) {
            q[0] = w0; q[10] = w1; q[20] = w2; q[30] = w3; q[40] = w4;
        }
    }
}
#endif

#if defined(ACCEL)
#include "kws_accel_model.h"

#define DOORBELL (*(volatile uint32_t *)0x0000FFBCu)
#ifndef PATCH_LEAD
#define PATCH_LEAD 8                    // input rows laid out before the accelerator starts
#endif
static uint32_t ALIGN8 pooled_w[NCH / 4], ALIGN8 logits_w[4];   // 12 logits and 4 unused

#define A(p) ((uint32_t)(p))
#define CTRL(dw, single, last, rewind, k, oc, yzp) \
    ((dw) | (single) << 1 | (last) << 2 | (rewind) << 3 | ((k) - 1) << 4 | \
     ((oc) / 8 - 1) << 8 | (uint32_t)((yzp) & 0xFF) << 16)
// Parameter address and kernel shape: a sum, which the linker can fill in. Data addresses are 0x0008xxxx.
#define SHAPE(pr, kw, kh, pad) \
    (A(pr) - 0x80000u + ((uint32_t)((kw) - 1) << 16 | (uint32_t)((kh) - 1) << 24 | (uint32_t)(pad) << 31))
#define MATMUL(in, st, pr, out, npx, k, oc, yzp, single, last) \
    {CTRL(0, single, last, 0, k, oc, yzp), A(in), A(st), A(out), 0, (npx) | (oc) << 16, 0, SHAPE(pr, 1, 1, 0)}
#define DWCONV(in, st, pr, out, yzp) \
    {CTRL(1, 0, 0, 0, 9, NCH, yzp), A(in), A(st), A(out), NCH | (5 * NCH) << 16, \
     (5 * NCH) | NCH << 16, 4 | 24 << 8 | 4 << 16 | 24 << 24, SHAPE(pr, 3, 3, 1)}
#define AVGPOOL(in, st, pr, out) \
    {CTRL(1, 0, 0, 1, 16, NCH, 0), A(in), A(st), A(out), NCH | (5 * NCH) << 16, \
     NCH | NCH << 16, 4 | 24 << 8, SHAPE(pr, 5, 25, 0)}

static const uint32_t ALIGN8 net[11][8] = {
    MATMUL(buf_b, st_c1, pr_c1, buf_a, NPIX, 10, NCH, C1_YZP, 0, 0),
    DWCONV(buf_a, st_dw0, pr_dw0, buf_b, DW0_YZP),
    MATMUL(buf_b, st_pw0, pr_pw0, buf_a, NPIX, 16, NCH, PW0_YZP, 0, 0),
    DWCONV(buf_a, st_dw1, pr_dw1, buf_b, DW1_YZP),
    MATMUL(buf_b, st_pw1, pr_pw1, buf_a, NPIX, 16, NCH, PW1_YZP, 0, 0),
    DWCONV(buf_a, st_dw2, pr_dw2, buf_b, DW2_YZP),
    MATMUL(buf_b, st_pw2, pr_pw2, buf_a, NPIX, 16, NCH, PW2_YZP, 0, 0),
    DWCONV(buf_a, st_dw3, pr_dw3, buf_b, DW3_YZP),
    MATMUL(buf_b, st_pw3, pr_pw3, buf_a, NPIX, 16, NCH, PW3_YZP, 0, 0),
    AVGPOOL(buf_a, st_pool, pr_pool, pooled_w),
    MATMUL(pooled_w, st_fc, pr_fc, logits_w, 1, 16, 16, FC_YZP, 1, 1),
};

#include "softmax_fast.h"

static void infer(const int8_t *x, int8_t *y) {
    // The accelerator starts on conv1 while the core still lays out its later patches. It takes the
    // patches 8 pixels (3.2 input rows) at a time, one group per about 360 cycles
    // (64 channels x 5 beats of weights, 40 of inputs); the core
    // lays that out in about 290. The core never waits for the accelerator, so its lead is fixed at compile time;
    // tb_kws_accel.sv checks that no word is read before it is written, and reports the margin.
    conv1_patches(x, buf_b, -4, PATCH_LEAD);
    MARK(1);
    asm volatile("" ::: "memory");       // buf_a is the accelerator's now
    DOORBELL = 0xACCE0000u | (A(net) & 0xFFFFu);
    conv1_patches(x, buf_b, PATCH_LEAD, 54);
    while (DOORBELL)
#ifdef POLL                              // rarely: every load takes a cycle from it
        for (int i = 0; i < 64; i++) asm volatile("");
#else
        asm volatile("wfi");             // sleeps until the accelerator is idle
#endif
    asm volatile("" ::: "memory");
    MARK(2);
    softmax_fast((const int8_t *)logits_w, y);
}

#elif defined(CPU_TUNED)
// GCC either leaves stalls in this loop or unrolls it into stack spills, so it
// is scheduled by hand: 8 products per pass in 35 instructions, no stalls
// (4.5 cycles per MAC). n is a multiple of 8.
static inline int32_t dot(const int8_t *a, const int8_t *b, int n, int32_t acc) {
    const int8_t *e = a + n;
    asm volatile("1:\n"
        "lb t0, 0(%[a])\n"
        "lb t1, 1(%[a])\n"
        "lb t2, 2(%[a])\n"
        "lb t3, 3(%[a])\n"
        "lb t4, 0(%[b])\n"
        "lb t5, 1(%[b])\n"
        "lb t6, 2(%[b])\n"
        "lb a7, 3(%[b])\n"
        "mul t0, t0, t4\n"
        "mul t1, t1, t5\n"
        "mul t2, t2, t6\n"
        "mul t3, t3, a7\n"
        "add %[acc], %[acc], t0\n"
        "add %[acc], %[acc], t1\n"
        "add %[acc], %[acc], t2\n"
        "add %[acc], %[acc], t3\n"
        "addi %[a], %[a], 8\n"
        "addi %[b], %[b], 8\n"
        "lb t0, -4(%[a])\n"
        "lb t1, -3(%[a])\n"
        "lb t2, -2(%[a])\n"
        "lb t3, -1(%[a])\n"
        "lb t4, -4(%[b])\n"
        "lb t5, -3(%[b])\n"
        "lb t6, -2(%[b])\n"
        "lb a7, -1(%[b])\n"
        "mul t0, t0, t4\n"
        "mul t1, t1, t5\n"
        "mul t2, t2, t6\n"
        "mul t3, t3, a7\n"
        "add %[acc], %[acc], t0\n"
        "add %[acc], %[acc], t1\n"
        "add %[acc], %[acc], t2\n"
        "add %[acc], %[acc], t3\n"
        "bne %[a], %[e], 1b\n"
        : [a] "+r"(a), [b] "+r"(b), [acc] "+r"(acc) : [e] "r"(e)
        : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "a7", "memory");
    return acc;
}
// Requantize without 64-bit branches: same result as mbqm for m > 0, shift < 0.
static inline int32_t rq(int32_t x, int32_t m, int shift) {
    int32_t v = (int32_t)(((int64_t)x * m + (1 << 30)) >> 31);
    return (v + (1 << (-shift - 1)) + (v >> 31)) >> -shift;
}
static void pw_t(const int8_t *x, int8_t *y, const int8_t *w, const int32_t *b,
                 const int32_t *m, const int8_t *s, int yzp) {
    for (int p = 0; p < NPIX; p++, x += NCH)
        for (int oc = 0; oc < NCH; oc++)
            *y++ = clamp8(rq(dot(x, &w[oc * NCH], NCH, b[oc]), m[oc], s[oc]) + yzp);
}
static void dw_t(const int8_t *x, int8_t *y, const int8_t *w, const int32_t *b,
                 const int32_t *m, const int8_t *s, int yzp) {
    for (int oy = 0; oy < 25; oy++)
        for (int ox = 0; ox < 5; ox++) {
            int ky0 = oy == 0, ky1 = oy == 24 ? 2 : 3, kx0 = ox == 0, kx1 = ox == 4 ? 2 : 3;
            for (int c = 0; c < NCH; c++) {
                int32_t acc = b[c];
                for (int ky = ky0; ky < ky1; ky++) {
                    const int8_t *xr = &x[((oy - 1 + ky) * 5 + ox - 1) * NCH + c];
                    const int8_t *wr = &w[ky * 3 * NCH + c];
                    if (kx1 - kx0 == 3) {
                        int32_t a0 = xr[0], a1 = xr[NCH], a2 = xr[2 * NCH];
                        int32_t w0 = wr[0], w1 = wr[NCH], w2 = wr[2 * NCH];
                        acc += (a0 + 128) * w0 + (a1 + 128) * w1 + (a2 + 128) * w2;
                    } else {
                        for (int kx = kx0; kx < kx1; kx++)
                            acc += (xr[kx * NCH] + 128) * wr[kx * NCH];
                    }
                }
                *y++ = clamp8(rq(acc, m[c], s[c]) + yzp);
            }
        }
}
static void infer(const int8_t *x, int8_t *y) {
    int8_t *a = (int8_t *)buf_a, *b = (int8_t *)buf_b, pooled[NCH], logits[12];
    static int32_t c1_bf[NCH];           // conv1 biases with the zero point folded in
    if (!c1_bf[0])
        for (int c = 0; c < NCH; c++) {
            int32_t sum = 0;
            for (int i = 0; i < 40; i++) sum += c1_w[c * 40 + i];
            c1_bf[c] = c1_b[c] - C1_XZP * sum;
        }
    conv1_patches(x, buf_b, -4, 54);
    MARK(1);
    int8_t *o = a;
    for (int p = 0; p < NPIX; p++)
        for (int c = 0; c < NCH; c++)
            *o++ = clamp8(rq(dot(&b[p * 40], &c1_w[c * 40], 40, c1_bf[c]), c1_m[c], c1_s[c]) + C1_YZP);
    MARK(3); dw_t(a, b, dw0_w, dw0_b, dw0_m, dw0_s, DW0_YZP);
    MARK(4); pw_t(b, a, pw0_w, pw0_b, pw0_m, pw0_s, PW0_YZP);
    MARK(5); dw_t(a, b, dw1_w, dw1_b, dw1_m, dw1_s, DW1_YZP);
    MARK(6); pw_t(b, a, pw1_w, pw1_b, pw1_m, pw1_s, PW1_YZP);
    MARK(7); dw_t(a, b, dw2_w, dw2_b, dw2_m, dw2_s, DW2_YZP);
    MARK(8); pw_t(b, a, pw2_w, pw2_b, pw2_m, pw2_s, PW2_YZP);
    MARK(9); dw_t(a, b, dw3_w, dw3_b, dw3_m, dw3_s, DW3_YZP);
    MARK(10); pw_t(b, a, pw3_w, pw3_b, pw3_m, pw3_s, PW3_YZP);
    MARK(11); avgpool(a, pooled);
    fc(pooled, logits);
    MARK(2); softmax(logits, y);
}

#else
#define infer kws_infer
#endif

#ifdef SELFTEST
// Stand-alone program (tb_kws_soc.sv, or the chip): TFLite's 4 self-check
// vectors, result and halt word as in ../kws/kws.c.
#ifdef RUNS_WORD             // sw/bringup: the firmware writes the number of inferences there before it starts us
#define TESTS runs
#endif
#ifndef TESTS
#define TESTS N_TESTS
#endif
// Own symbol: asic/power times an inference by the PC entering it.
__attribute__((noinline)) void infer_entry(const int8_t *x, int8_t *y) { infer(x, y); }
int main(void) {
    static int16_t x[245];
    int8_t y[12];
    int32_t bad = 0;
#ifdef RUNS_WORD
    const int32_t runs = REPORT[RUNS_WORD];
    for (int k = 0, t = 0; k < runs; k++, t = (t + 1) % N_TESTS) {
#else
    for (int t = 0; t < TESTS; t++) {
#endif
        for (int i = 0; i < 490; i++) ((int8_t *)x)[i] = test_x[t * 490 + i];
        infer_entry((int8_t *)x, y);
        for (int i = 0; i < 12; i++) bad += y[i] != test_y[t * 12 + i];
    }
    REPORT[0] = bad;
    REPORT[1] = TESTS;
    HALT = bad ? 0xBAADC0DEu : 0xC001C0DEu;
    for (;;) {}
}
#else
int main(void) {
    int8_t y[12];
    for (;;) {
        MB_REQ = 1;
        while (MB_REQ == 1) {}
        infer(MB_X, y);
        for (int i = 0; i < 12; i++) MB_Y[i] = y[i];
    }
}
#endif
