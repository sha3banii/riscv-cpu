/* core_portme.c for this project's RV32I core. Based on
 * coremark/barebones/core_portme.c; see core_portme.h's own header
 * comment for why barebones_clock() is a meaningless throwaway
 * counter here rather than a real timer, and why that's fine.
 */
#include <stddef.h>
#include "coremark.h"
#include "core_portme.h"

#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

#define CLOCKS_PER_SEC 1
#define GETMYTIME(_t)              (*_t = barebones_clock())
#define MYTIMEDIFF(fin, ini)       ((fin) - (ini))
#define TIMER_RES_DIVIDER          1
#define SAMPLE_TIME_IMPLEMENTATION 1
#define EE_TICKS_PER_SEC           (CLOCKS_PER_SEC / TIMER_RES_DIVIDER)

static CORETIMETYPE start_time_val, stop_time_val;

/* Meaningless clock -- see core_portme.h's header. Just needs to be
 * monotonic enough that stop - start isn't negative; the real
 * measurement happens externally via cycle count, not this value. */
static volatile ee_u32 fake_clock_ticks = 0;
CORETIMETYPE
barebones_clock(void)
{
    return fake_clock_ticks++;
}

void
start_time(void)
{
    GETMYTIME(&start_time_val);
}
void
stop_time(void)
{
    GETMYTIME(&stop_time_val);
}
CORE_TICKS
get_time(void)
{
    CORE_TICKS elapsed
        = (CORE_TICKS)(MYTIMEDIFF(stop_time_val, start_time_val));
    return elapsed;
}
secs_ret
time_in_secs(CORE_TICKS ticks)
{
    secs_ret retval = ((secs_ret)ticks) / (secs_ret)EE_TICKS_PER_SEC;
    return retval;
}

ee_u32 default_num_contexts = 1;

void
portable_init(core_portable *p, int *argc, char *argv[])
{
    (void)argc;
    (void)argv;
    p->portable_id = 1;
}

/* Report convention: write the benchmark's final CRCs/iteration count
 * plus a halt magic word to a fixed region reserved at the top of
 * dmem (see sw/coremark/link.ld -- the stack starts just below this
 * region and only grows downward, so it never collides). Same halt-
 * then-watch-from-the-testbench pattern this project has used for
 * every riscv-arch-test run; the addresses here are independent of
 * that convention's own (this is a separate, standalone build, not
 * using RVMODEL macros at all).
 *
 * portable_fini only receives a pointer to the .port field inside
 * core_results, not the whole struct -- recovering the full struct
 * from it (offsetof, not a guess) is what makes the CRC fields
 * reachable without modifying core_main.c at all.
 */
#define COREMARK_REPORT_BASE 0x0000FFC0u
#define COREMARK_HALT_ADDR   0x0000FFF8u
#define COREMARK_HALT_MAGIC  0xC001C0DEu

void
portable_fini(core_portable *p)
{
    core_results *res
        = (core_results *)((char *)p - offsetof(core_results, port));

    volatile ee_u32 *report = (volatile ee_u32 *)COREMARK_REPORT_BASE;
    report[0] = res->crc;
    report[1] = res->crclist;
    report[2] = res->crcmatrix;
    report[3] = res->crcstate;
    report[4] = res->iterations;
    /* err: set by core_main.c's own known_id/known_crc comparison
     * (runs before portable_fini is ever called) -- 0 means every
     * validated category (list/matrix/state) matched CoreMark's own
     * built-in known-good reference exactly. A real, automatic
     * correctness signal, not just "didn't crash." */
    report[5] = (ee_u32)res->err;

    *(volatile ee_u32 *)COREMARK_HALT_ADDR = COREMARK_HALT_MAGIC;

    p->portable_id = 0;
    while (1) { }
}
