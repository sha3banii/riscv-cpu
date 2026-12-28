// Host check: softmax_fast against kws.c's softmax: gcc -O2 -I../kws sm_check.c && ./a.out
#define main kws_main
#define HOST
#include "../kws/kws.c"
#undef main
#include "softmax_fast.h"
#include <stdlib.h>
int main(void) {
    long bad = 0, n = 20000000;
    for (long t = 0; t < n; t++) {
        int8_t x[12], a[12], b[12];
        int spread = 1 + rand() % 256, top = rand() % 256 - 128;
        for (int i = 0; i < 12; i++) { int v = top - rand() % spread; x[i] = v < -128 ? -128 : v; }
        softmax(x, a); softmax_fast(x, b);
        for (int i = 0; i < 12; i++) if (a[i] != b[i]) { bad++; break; }
    }
    printf("%ld of %ld vectors differ\n", bad, n);
    return bad != 0;
}
