// First tests of the real chip, on Caravel's evaluation board (docs/bringup.md). Runs on Caravel's management core and
// reports over the UART, 9600 baud with the board's 10MHz clock:
//   registers, every word of both memories, our core alone, keyword spotting, visual wake words,
//   then keyword spotting at rising clock speeds, then loops of fixed activity for an ammeter.
// Each step says what it does before it does it: if the chip hangs, the last line says where.
// The management GPIO (LED) ends at 1 if everything up to the speed test passed.
// SIM: short version for bench/caravel/bringup, which reads the text from writes to an unused address. With SIM_VWW
// (visual wake words), SIM_SPEED or SIM_POWER (the last loop) the text goes over the UART, as on the board.
#include <defs.h>
#include "fast_flash.h"
// The three programs: each header defines the same names.
#define prog_imem smoke_imem
#define prog_dmem smoke_dmem
#include "smoke_image.h"
enum { SMOKE_I = PROG_IMEM_WORDS };
#undef PROG_IMEM_WORDS
#undef PROG_DMEM_WORDS
#undef prog_imem
#undef prog_dmem
#define prog_imem kws_imem
#define prog_dmem kws_dmem
#include "kws_image.h"
enum { KWS_I = PROG_IMEM_WORDS, KWS_D = PROG_DMEM_WORDS };
#undef PROG_IMEM_WORDS
#undef PROG_DMEM_WORDS
#undef prog_imem
#undef prog_dmem
#ifndef NO_VWW
#define prog_imem vww_imem
#define prog_dmem vww_dmem
#include "vww_image.h"
enum { VWW_I = PROG_IMEM_WORDS, VWW_D = PROG_DMEM_WORDS };
#undef prog_imem
#undef prog_dmem
#endif

#define OURS(a) ((volatile unsigned *)(0x30000000 + (a)))
#define CTRL    OURS(0)
#define STATUS  OURS(4)
#define CYCLES  OURS(8)
#define IMEM    OURS(0x10000)
#define DATA(a) OURS(0x20000 + (a))
#define RESULT  DATA(0xFFC0)
enum { RUN = 1, DONE = 2, FAILED = 4, MISALIGNED = 8 };

#ifdef SIM
enum { XCLK_MHZ = 40, KWS_RUNS = 1, FAST_RUNS = 1, LOCK = 1000, TIMEOUT = 20000,
       PAUSE = 300, LOOP_SLOW = 1, LOOP_FAST = 1, LOOP_MUL = 5, LOOP_MGMT = 6 };
#else
enum { XCLK_MHZ = 10, KWS_RUNS = 4, FAST_RUNS = 4000, LOCK = 20000, TIMEOUT = 20000000,
       PAUSE = 30000000, LOOP_SLOW = 10000, LOOP_FAST = 40000, LOOP_MUL = 15, LOOP_MGMT = 4 };
#endif

#if !defined SIM || defined SIM_VWW || defined SIM_SPEED || defined SIM_POWER
#define USE_UART
#endif
static void out(char c) {
#ifndef USE_UART
    *OURS(0x10) = c;
#else
    if (c == '\n') out('\r');
    while (reg_uart_txfull) {}
    reg_uart_data = c;
#endif
}
static void say(const char *s) { while (*s) out(*s++); }
static void hex(unsigned v) { for (int i = 28; i >= 0; i -= 4) out("0123456789abcdef"[v >> i & 15]); }
static void dec(unsigned v) {                    // no divide instruction here
    static const unsigned p[] = {1000000000, 100000000, 10000000, 1000000, 100000, 10000, 1000, 100, 10, 1};
    int seen = 0;
    for (int i = 0; i < 10; i++) {
        int d = 0;
        while (v >= p[i]) { v -= p[i]; d++; }
        if (d || seen || i == 9) { out('0' + d); seen = 1; }
    }
}
static void wait(int n) { while (n--) asm volatile("nop"); }
static void sent(void) {                         // the UART stores 16 characters: all out, before the clock changes
#ifdef USE_UART
    while (!uart_txempty_read()) {}
    wait(4000);                                  // the last one takes 10,400 cycles
#endif
}
static int errors;
static void verdict(int bad) { say(bad ? "FAIL\n" : "ok\n"); errors += bad != 0; }

static void copy(volatile unsigned *d, const unsigned *s, int n) { for (const unsigned *e = s + n; s != e; ) *d++ = *s++; }
// 0: done and passed.
static unsigned run(void) {
    unsigned st = 0;
    *CTRL = 1;
    for (int i = 0; i < TIMEOUT && !(st & DONE); i++) st = *STATUS;
    *CTRL = 0;
    return (st & DONE ? 0 : 0x100) | (st & (FAILED | MISALIGNED));
}

static int registers(void) {
    int bad = 0;
    *CTRL = 0; bad |= *CTRL & 1;
    bad |= *STATUS & RUN;
    return bad;
}
// Every word gets its own value, then the inverse: finds stuck bits, and words or banks that answer for each other.
static unsigned value(unsigned a) { return (a << 16 | a) ^ 0x5A3CC396u; }
static unsigned next(unsigned i) {
#ifdef SIM                                       // 0, 1, 2, 4 ... 256, 512, 768 ...: still pairs that differ in one address bit, for every bit
    return i == 0 ? 1 : i < 256 ? 2 * i : i + 256;
#else
    return i + 1;
#endif
}
static int memory(volatile unsigned *m, unsigned words) {
    int bad = 0;
    for (unsigned inv = 0; ; inv = ~0u) {
        for (unsigned i = 0; i < words; i = next(i)) m[i] = value(i) ^ inv;
        for (unsigned i = 0; i < words; i = next(i)) {
            unsigned got = m[i], want = value(i) ^ inv;
            if (got != want && bad++ < 8) { say("\n  at "); hex((unsigned)(m + i)); say(" wrote "); hex(want); say(" read "); hex(got); say(" "); }
        }
        if (inv) break;
    }
    if (bad) { say("\n  wrong words: "); dec(bad); say(" "); }
    return bad;
}
static int core(void) {                          // bench/caravel/soc_smoke/soc_smoke.S: a loop, multiply, divide
    static const unsigned want[] = {5050, 7006652, 142857, 0xFFFFFFFE, 0x40000000, 0xFFFFFFFF};
    copy(IMEM, smoke_imem, SMOKE_I);
    for (int i = 0; i < 6; i++) RESULT[i] = 0x55555555;
    unsigned st = run();
    int bad = st != 0;
    for (int i = 0; i < 6; i++) bad += RESULT[i] != want[i];
    return bad;
}
static void kws_load(unsigned runs) {
    copy(IMEM, kws_imem, KWS_I); copy(DATA(0), kws_dmem, KWS_D);
    RESULT[3] = runs;
    RESULT[0] = RESULT[1] = ~0u;                 // an earlier run's results must not pass for this one's
}
// The result of `runs` inferences. Our clock must be slow again.
static int kws_result(unsigned st, unsigned runs) {
    unsigned wrong = RESULT[0];
    say("status "); hex(st);
    if (!(st & 0x100)) { say(", wrong outputs "); dec(wrong); say(", cycles "); dec(CYCLES[0]); }
    say(": ");
    return st || wrong || RESULT[1] != runs;
}
static int kws(void) { kws_load(KWS_RUNS); return kws_result(run(), KWS_RUNS); }

#ifndef NO_VWW
static __attribute__((noinline, section(".data.code"))) const unsigned *copy_rows(const unsigned *s, int rows) {   // as run_vww.c
    volatile unsigned *block = DATA(XA + 8);
    for (int j = 0; j < rows; j++) {
        volatile unsigned *d = block;
        if (j & 1) { d += 2; block += XJ / 4; }
        for (int b = 0; b < 36; b++, d += 6, s += 2) { d[0] = s[0]; d[1] = s[1]; }
    }
    return s;
}
static int vww(void) {
    const unsigned *(*volatile rows)(const unsigned *, int) = copy_rows;
    int bad = 0;
    copy(IMEM, vww_imem, VWW_I); copy(DATA(0), vww_dmem, VWW_D);
    for (int i = 0; i < PROG_REST; i++) *DATA(prog_rest[i][0]) = prog_rest[i][1];
    const unsigned *s = images[0];
    for (int k = 0; k < IMAGES; k++) {
        copy(DATA(XS), s, 72); s += 72;
        for (int part = 0; part < 12; part++) {
            s = rows(s, part < 11 ? 8 : 7);
            if (part == 11) *RESULT = ~0u;       // as in kws_load
            bad |= run();
        }
        unsigned got = *RESULT & 0xFFFF;
        say(got == (want[k] & 0xFFFF) ? "right " : "wrong ");
        bad |= got != (want[k] & 0xFFFF);
    }
    return bad;
}
#endif

// Caravel's clock generator: XCLK times `mul`, divided by `mgmt` for the management core (at most 40MHz) and by `ours`
// for our core: 2 to 7, or 0 for undivided. Never 1: the divider's output then stops until a reset (Caravel's
// clock_div.v). While it is on, the UART has the wrong speed, and the board's clock is no longer there to compare with:
// bench/caravel/bringup in simulation, the host's watch (host.py) or a scope on GPIO 15 on the board.
static void fast(int mul, int mgmt, int ours) {
    reg_hkspi_pll_divider = mul;
    reg_hkspi_pll_source = ours << 3 | mgmt;
    reg_hkspi_pll_ena = 1;
    wait(LOCK);
    reg_hkspi_pll_bypass = 0;
    wait(100);
}
static void slow(void) { reg_hkspi_pll_bypass = 1; wait(100); reg_hkspi_pll_ena = 0; }

static void speed(void) {
    // {multiplier, divider of the management core, our divider}; with 10MHz: 50, 60, 70, 75 ... 150MHz
    static const unsigned char t[][3] = {
#ifdef SIM
        {5, 6, 2}, {5, 6, 0},                       // the simulated generator makes 169 to 214MHz
#else
        {10, 3, 2}, {12, 4, 2}, {14, 4, 2}, {15, 4, 2}, {16, 4, 2}, {17, 5, 2}, {18, 5, 2}, {19, 5, 2},
        {20, 5, 2}, {21, 6, 2}, {11, 3, 0}, {12, 4, 0}, {13, 4, 0}, {14, 4, 0}, {15, 4, 0},
#endif
    };
    int top = 0;
    for (unsigned i = 0; i < sizeof t / sizeof *t; i++) {
        int mhz = 0;
        for (int k = 0; k < t[i][0]; k++) mhz += XCLK_MHZ;
        if (t[i][2] == 2) mhz >>= 1;
        kws_load(FAST_RUNS);
        say("SPEED "); dec(mhz); say("MHz start\n"); sent();
        fast(t[i][0], t[i][1], t[i][2]);
        unsigned st = run();
        slow();
        say("SPEED "); dec(mhz); say("MHz end, ");
        int bad = kws_result(st, FAST_RUNS);
        say(bad ? "FAIL\n" : "ok\n");
        if (bad) break;                          // the faster ones fail too, and could upset the bus
        top = mhz;
    }
    say("fastest with all outputs right: "); dec(top); say("MHz\n");
}

#if !defined SIM || defined SIM_POWER
static void power(void) {                        // the current into vccd1: docs/bringup.md
    for (;;) {
        say("POWER our clock stopped, 20s\n");
        wait(PAUSE);
        kws_load(LOOP_SLOW);
        say("POWER keyword spotting without a pause, at the board's clock\n");
        kws_result(run(), LOOP_SLOW); say("\n");
        kws_load(LOOP_FAST);
        say("POWER keyword spotting without a pause, at 75MHz\n"); sent();
        fast(LOOP_MUL, LOOP_MGMT, 2);
        unsigned st = run();
        slow();
        kws_result(st, LOOP_FAST); say("\n");
    }
}
#endif

void main() {
    reg_gpio_mode1 = 1; reg_gpio_mode0 = 0; reg_gpio_ien = 1; reg_gpio_oe = 1;
    reg_gpio_out = 0;
#ifdef USE_UART
    reg_uart_enable = 1;                         // before the pin: until then it is low, which looks like a character
    reg_mprj_io_6 = GPIO_MODE_MGMT_STD_OUTPUT;   // UART
    reg_mprj_io_15 = GPIO_MODE_MGMT_STD_OUTPUT;  // our clock, for a scope
    reg_mprj_io_16 = GPIO_MODE_USER_STD_OUTPUT;  // our "done"
    reg_mprj_xfer = 1;
    while (reg_mprj_xfer == 1) {}
    wait(2000);                                  // some quiet, so that the receiver finds the first character's start
    reg_clk_out_dest = CLOCK2_MONITOR;
#endif
    reg_wb_enable = 1;
#ifdef SIM
    fast_flash(kws_dmem);                        // saves half of the simulation
#endif
#if !defined SIM_POWER && !defined SIM_SPEED
    say("\nriscv-cpu bring-up\nregisters: ");  verdict(registers());
    say("program memory: ");                    verdict(memory(IMEM, 1024));
    say("data memory: ");                       verdict(memory(DATA(0), 16384));
    say("core: ");                              verdict(core());
    say(fast_flash(kws_dmem) ? "flash: fast\n" : "flash: slow\n");
#ifndef SIM_VWW
    say("keyword spotting: ");                  verdict(kws());
#endif
#ifndef NO_VWW
    say("visual wake words: ");                 verdict(vww());
#endif
    say("steps failed: "); dec(errors); say("\n");
#endif
#if !defined SIM_VWW && !defined SIM_POWER
    speed();
#endif
#ifndef SIM_POWER
    reg_gpio_out = errors == 0;
    say("END\n");
#endif
#if !defined SIM || defined SIM_POWER
    power();
#endif
    for (;;) {}
}
