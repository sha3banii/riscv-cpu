// Native: writes n test vectors (490 input bytes + 12 output bytes each) as a
// $readmemh byte file. Outputs come from ../kws/kws.c, which matches TFLite on
// 5,000 random inputs and MLPerf's 4,890 real clips (bench/kws/README.md). The
// first N_TESTS vectors are TFLite's own, from kws_model.h.
#define HOST
#define main kws_host_main
#include "../kws/kws.c"
#undef main
#include <stdlib.h>
int main(int argc, char **argv) {
    int n = argc > 1 ? atoi(argv[1]) : 4;
    srand(7);
    for (int t = 0; t < n; t++) {
        int8_t x[490], y[12];
        // After TFLite's: full range, smooth, and small-amplitude inputs, and flat ones.
        int kind = t % 4, amp = 1 + rand() % 60, v = rand() % 256 - 128;
        for (int i = 0; i < 490; i++) {
            if (t < N_TESTS) x[i] = test_x[t * 490 + i];
            else if (kind == 0) x[i] = (int8_t)(rand() % 256 - 128);
            else if (kind == 1) { v += rand() % 41 - 20; x[i] = clamp8(v); v = x[i]; }
            else if (kind == 2) x[i] = clamp8(v + rand() % amp - amp / 2);
            else x[i] = clamp8(rand() % 8 ? v : -v);
        }
        kws_infer(x, y);
        if (t < N_TESTS)
            for (int i = 0; i < 12; i++) if (y[i] != test_y[t * 12 + i]) { fprintf(stderr, "kws.c differs from TFLite\n"); return 1; }
        for (int i = 0; i < 490; i++) printf("%02x\n", (uint8_t)x[i]);
        for (int i = 0; i < 12; i++) printf("%02x\n", (uint8_t)y[i]);
    }
    return 0;
}
