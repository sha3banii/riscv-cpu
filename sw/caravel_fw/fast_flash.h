// Runs Caravel's flash at half the core's clock instead of a quarter: copies from flash take 85 clocks a word, not 149.
// Reads some words before and after; if they differ, the board can't do it and the slower clock comes back.
// In RAM, so that no instruction is fetched from the flash while its clock is on trial.
static __attribute__((noinline, section(".data.code"))) int fast_flash_ram(const volatile unsigned *p) {
    volatile unsigned *div = (volatile unsigned *)CSR_FLASH_PHY_CLK_DIVISOR_ADDR;
    unsigned slow[8], was = *div, bad = 0;
    for (int i = 0; i < 8; i++) slow[i] = p[i];
    *div = 0;
    for (int i = 0; i < 8; i++) bad |= slow[i] ^ p[i];
    if (bad) *div = was;
    return !bad;
}
static int fast_flash(const void *p) {           // p: 8 words in flash, not all alike
    int (*volatile f)(const volatile unsigned *) = fast_flash_ram;      // too far for a direct call
    return f((const volatile unsigned *)p);
}
