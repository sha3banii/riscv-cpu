// Visual wake words on the core and its accelerator, 64KB of data memory; README.md has the memory map.
// The host starts the core 12 times per image, each time with 8 more image rows in memory. All state is in memory.
#include <stdint.h>
#include "vww_gen.h"
#define MEM(a) ((volatile uint32_t *)(0x80000u + (a)))
#define SM_N 2
static inline int32_t rdbypot(int32_t x, int e) {        // as kws.c, which softmax_fast.h builds on
    if (e == 0) return x;
    int32_t mask = (int32_t)((1u << e) - 1), rem = x & mask;
    return (x >> e) + (rem > (mask >> 1) + (x < 0));
}
static inline int8_t clamp8(int32_t v) { return v < -128 ? -128 : v > 127 ? 127 : v; }
static inline int clz(uint32_t v) { int n = 0; while (!(v >> 31)) { v <<= 1; n++; } return n; }   // libgcc's needs a 256-byte table
#define __builtin_clz clz
#include "softmax_fast.h"

static void run(uint32_t list) {
    *MEM(0xFFBC) = 0xACCE0000u | list;
    while (*MEM(0xFFBC)) asm volatile("wfi");
}
static void part(int from, int to) {                     // operations from..to-1 of the strip's list
    volatile uint32_t *d = MEM(LIST1 + 32 * (to - 1));
    uint32_t w = *d;
    *d = w | 4;
    run(LIST1 + 32 * from);
    *d = w;
}
static void pad16(uint32_t a, int n) {                   // n bytes of the input zero point
    for (volatile uint32_t *p = MEM(a), *e = p + n / 4; p != e; p += 4) p[0] = p[1] = p[2] = p[3] = 0x80808080u;
}
#define pad(a, n) do { _Static_assert((n) % 16 == 0, "pad"); pad16(a, n); } while (0)
// The first layer's operations. They lie where layer 7's last rows go, so every image makes them again.
static void make_list0(void) {
    static const uint32_t back[8] = KEPT_BACK, twice[8] = TWICE, keep[8] = KEEP;
    volatile uint32_t *d = MEM(LIST0);
    for (int k = 0; k < 8; k++) { d[k] = back[k]; d[8 + k] = twice[k]; d[8 * (N0 - 1) + k] = keep[k]; }
    d += 16;
    for (int j = 0; j < 4; j++) {
        uint32_t w = W0, x = XA + XJ * j, y = B0 + (2 + j) * R0 + 8;
        for (int q = 0; q < 4; q++, x += q > 1 ? 24 : 0, y += 8, d += 8, w += 384) {
            d[0] = D0; d[1] = x; d[2] = w; d[3] = y; d[4] = 0; d[5] = D5; d[6] = D6; d[7] = P0;
        }
    }
}
static void strip(int i) {
    *MEM(PICK) = i >= 2 ? L7 + 384 * (i - 2) : XA + 1024;    // layer 7's row; the first two passes have none
}
int main(void) {
    int i = *MEM(0xFFF0);
    if (i == 0) {
        make_list0();
        pad(B0, 6 * R0); pad(B4, 4 * R4);
    }
    for (uint32_t a = XA + 36 * 24; a < XA + 4 * XJ; a += XJ) MEM(a)[0] = MEM(a)[2] = MEM(a)[4] = 0x80808080u;           // right of the image
    if (i == 11) for (int b = 0; b < 36; b++) MEM(XA + 3 * XJ + 24 * b + 16)[0] = MEM(XA + 3 * XJ + 24 * b + 16)[1] = 0x80808080u;   // below the image
    strip(i);
    run(LIST0);
    run(LIST1);
    if (i == 0) pad(B4, R4);                             // the row above layer 4's first
    if (i == 11) {                                       // two more passes, with padding below the maps
        strip(12);
        pad(B0 + 2 * R0, R0); part(0, A1);
        pad(PAD2, R2);        part(A1, A2);
        pad(B4 + 3 * R4, R4); part(A2, N1);
        strip(13);
        pad(B6 + 2 * R6, R6); part(A3, N1);
        run(LIST2);
        softmax_fast((const int8_t *)MEM(FCO), (int8_t *)MEM(0xFFC0));
        i = -1;
    }
    *MEM(0xFFF0) = i + 1;
    *(volatile uint32_t *)0xFFF8 = 0xC001C0DE;
    for (;;) asm volatile("wfi");
}
