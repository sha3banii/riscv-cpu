// kws.c's softmax for the core, bit for bit: every exponential is computed once, and the fixed-point
// product has no sign cases. sm_check.c compares the two on the host.
static inline int32_t rdhm(int32_t a, int32_t b) {   // srdhm, except for INT32_MIN * INT32_MIN: not reached here
    return (int32_t)(((int64_t)a * b + (1 << 30)) >> 31);
}
static int32_t exp_neg_fast(int32_t a) {             // exp_neg, a < 0
    static const int32_t mult[7] = {1672461947, 1302514674, 790015084, 290630308, 39332535, 720401, 242};
    const int32_t c = 1895147668, quarter = 1 << 24;
    int32_t a_mod = (a & (quarter - 1)) - quarter;
    int32_t x = a_mod * 32 + (1 << 28);              // -2^29 <= a_mod * 32 < 0: no saturation
    int32_t x2 = rdhm(x, x), x3 = rdhm(x2, x), x4 = rdhm(x2, x2);
    int32_t r = c + rdhm(c, x + rdbypot(rdhm(rdbypot(x4, 2) + x3, 715827883) + x2, 1));
    uint32_t rem = (uint32_t)(a_mod - a) >> 24;
    for (const int32_t *m = mult; rem; rem >>= 1, m++) if (rem & 1) r = rdhm(r, *m);
    return r;
}
#ifndef SM_N
#define SM_N 12
#endif
static void softmax_fast(const int8_t *x, int8_t *y) {
    int32_t e[SM_N], mx = -128, sum = 0;
    for (int i = 0; i < SM_N; i++) if (x[i] > mx) mx = x[i];
    for (int i = 0; i < SM_N; i++) {
        int32_t d = x[i] - mx;
        e[i] = d == 0 ? INT32_MAX : d < SM_DIFF_MIN ? -1 : exp_neg_fast(rdhm(d * (1 << SM_SHIFT), SM_MULT));
        if (e[i] >= 0) sum += rdbypot(e[i], 12);
    }
    int headroom = __builtin_clz((uint32_t)sum);
    int32_t half = (int32_t)((((uint32_t)sum << headroom) - (1u << 31)) >> 1) + (1 << 30);   // one_over_one_plus_x
    int32_t s = 1515870810 + rdhm(half, -1010580540);
    for (int i = 0; i < 3; i++) s += rdhm(s, (1 << 29) - rdhm(half, s)) * 4;
    s = s >= 1 << 30 ? INT32_MAX : s * 2;
    for (int i = 0; i < SM_N; i++) y[i] = e[i] < 0 ? -128 : clamp8(rdbypot(rdhm(s, e[i]), 35 - headroom) - 128);
}
