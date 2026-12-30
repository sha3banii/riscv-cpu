// How fast Caravel's management core can fill our data memory. Each phase writes N words to its own 1KB of our
// data memory; load.py times the acknowledges. RAM_CODE: the loop runs from Caravel's RAM, so that its
// instructions don't come from the flash the data is read from.
#include <firmware_apis.h>
#define N 96
#define DST(p) ((volatile unsigned *)0x30020000 + 0x100 * (p))
#define RAM_CODE __attribute__((noinline, section(".data.code")))
static const unsigned src[4 * N] = {[0 ... 4 * N - 1] = 0x5A3C9671};

static __attribute__((noinline)) void copy_flash(volatile unsigned *d, const unsigned *s) { // as run_program.c
    for (int i = 0; i < N; i++) d[i] = s[i];
}
static RAM_CODE void copy_ram(volatile unsigned *d, const volatile unsigned *s) {
    for (int i = 0; i < N; i++) d[i] = s[i];
}
static RAM_CODE void copy8_ram(volatile unsigned *d, const volatile unsigned *s) {
    for (int i = 0; i < N; i += 8) {
        d[i] = s[i]; d[i+1] = s[i+1]; d[i+2] = s[i+2]; d[i+3] = s[i+3];
        d[i+4] = s[i+4]; d[i+5] = s[i+5]; d[i+6] = s[i+6]; d[i+7] = s[i+7];
    }
}
static RAM_CODE void fill8_ram(volatile unsigned *d, unsigned v) {
    for (int i = 0; i < N; i += 8) {
        d[i] = v; d[i+1] = v; d[i+2] = v; d[i+3] = v; d[i+4] = v; d[i+5] = v; d[i+6] = v; d[i+7] = v;
    }
}
void main() {
    ManagmentGpio_write(0);
    ManagmentGpio_outputEnable();
    User_enableIF();
    USER_writeWord(0, 0);                                  // our core in reset
    void (*volatile cp)(volatile unsigned *, const volatile unsigned *) = copy_ram;     // too far for a direct call
    void (*volatile cp8)(volatile unsigned *, const volatile unsigned *) = copy8_ram;
    void (*volatile fl)(volatile unsigned *, unsigned) = fill8_ram;
    copy_flash(DST(0), src);
    cp(DST(1), src + N);
    fl(DST(2), 0x5A3C9671);                                // no flash: the core and the bus alone
    *(volatile unsigned *)CSR_FLASH_PHY_CLK_DIVISOR_ADDR = 0;   // flash clock: half the core's, not a quarter
    copy_flash(DST(3), src);
    cp(DST(4), src + 2 * N);
    cp8(DST(5), src + 3 * N);
    int bad = 0;
    for (int p = 0; p < 6; p++) for (int i = 0; i < N; i += 19) if (DST(p)[i] != 0x5A3C9671) bad++;
    if (!bad) ManagmentGpio_write(1);
    for (;;) {}
}
