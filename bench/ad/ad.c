// Fully connected layers from a list of steps that the host loads with their weights (ad_model.py).
#include <stdint.h>
struct step { uint32_t ni, no; const int32_t *p; const int8_t *x; int8_t *y; int32_t m; uint32_t s; int32_t zp; };
#define DMEM 0x80000u
#ifdef ACCEL     // the host has loaded a list of descriptors at 0xB400 (ad_accel.py)
int main(void) {
    volatile uint32_t *bell = (volatile uint32_t *)(DMEM + 0xFFBCu);
    *bell = 0xACCEB400u;
    while (*bell) asm volatile("wfi");
    *(volatile uint32_t *)0xFFF8 = 0xC001C0DE;
    for (;;) asm volatile("wfi");
}
#else
// 8 products per pass, scheduled for this pipeline (as kws_bench.c's dot). n is a multiple of 8.
static inline int32_t dot(const int8_t *a, const int8_t *b, int n, int32_t acc) {
    const int8_t *e = a + n;
#define L4(r, p, o) "lb " r "0, " #o "(" p ")\n"
    asm volatile("1:\n"
        "lb t0, 0(%[a])\n lb t1, 1(%[a])\n lb t2, 2(%[a])\n lb t3, 3(%[a])\n"
        "lb t4, 0(%[b])\n lb t5, 1(%[b])\n lb t6, 2(%[b])\n lb a7, 3(%[b])\n"
        "mul t0, t0, t4\n mul t1, t1, t5\n mul t2, t2, t6\n mul t3, t3, a7\n"
        "add %[acc], %[acc], t0\n add %[acc], %[acc], t1\n add %[acc], %[acc], t2\n add %[acc], %[acc], t3\n"
        "addi %[a], %[a], 8\n addi %[b], %[b], 8\n"
        "lb t0, -4(%[a])\n lb t1, -3(%[a])\n lb t2, -2(%[a])\n lb t3, -1(%[a])\n"
        "lb t4, -4(%[b])\n lb t5, -3(%[b])\n lb t6, -2(%[b])\n lb a7, -1(%[b])\n"
        "mul t0, t0, t4\n mul t1, t1, t5\n mul t2, t2, t6\n mul t3, t3, a7\n"
        "add %[acc], %[acc], t0\n add %[acc], %[acc], t1\n add %[acc], %[acc], t2\n add %[acc], %[acc], t3\n"
        "bne %[a], %[e], 1b\n"
        : [a] "+r"(a), [b] "+r"(b), [acc] "+r"(acc) : [e] "r"(e) : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "a7", "memory");
    return acc;
}
int main(void) {
    for (const struct step *q = (const struct step *)(DMEM + 0x100); q < (const struct step *)(DMEM + 0x200) && q->ni; q++) {
        const int32_t *b = (const int32_t *)(DMEM + (uint32_t)q->p); const int8_t *w = (const int8_t *)(b + q->no);
        const int8_t *x = (const int8_t *)(DMEM + (uint32_t)q->x); int8_t *y = (int8_t *)(DMEM + (uint32_t)q->y);
        for (uint32_t o = 0; o < q->no; o++, w += q->ni) {
            int32_t v = (int32_t)(((int64_t)dot(x, w, q->ni, b[o]) * q->m + (1ll << (30 + q->s))) >> 31 >> q->s) + q->zp;
            y[o] = v < -128 ? -128 : v > 127 ? 127 : v;
        }
    }
    *(volatile uint32_t *)0xFFF8 = 0xC001C0DE;
    for (;;) asm volatile("wfi");
}
#endif
