/* core_portme.h for this project's RV32I core (barebones, no OS, no
 * real timer peripheral). Based on coremark/barebones/core_portme.h,
 * adapted per its own porting guide's table.
 *
 * No real timer exists on this core (no CSRs at all -- see
 * docs/design-notes.md's riscv-tests entry for why). That's not
 * actually a problem: CoreMark/MHz = iterations * 1e6 / cycles, which
 * doesn't depend on any assumed clock frequency -- the Hz terms
 * cancel out algebraically. So instead of measuring wall-clock time
 * in-program, barebones_clock() below returns a throwaway counter
 * (CoreMark's own printed "Iterations/Sec"/"CoreMark 1.0" values are
 * therefore meaningless and ignored -- HAS_PRINTF=0 means they're
 * never even printed), and the REAL cycle count is measured
 * externally by the testbench watching from reset to the halt
 * convention in core_portme.c's portable_fini(), exactly like every
 * riscv-arch-test run this project has already verified this way.
 */
#ifndef CORE_PORTME_H
#define CORE_PORTME_H

#include <stddef.h>

#define HAS_FLOAT 0
#define HAS_TIME_H 0
#define USE_CLOCK 0
#define HAS_STDIO 0
#define HAS_PRINTF 0

#ifndef COMPILER_VERSION
#ifdef __GNUC__
#define COMPILER_VERSION "GCC"__VERSION__
#else
#define COMPILER_VERSION "unknown"
#endif
#endif
#ifndef COMPILER_FLAGS
#define COMPILER_FLAGS FLAGS_STR
#endif
#ifndef MEM_LOCATION
#define MEM_LOCATION "STACK"
#endif

typedef signed short   ee_s16;
typedef unsigned short ee_u16;
typedef signed int     ee_s32;
typedef double         ee_f32;
typedef unsigned char  ee_u8;
typedef unsigned int   ee_u32;
typedef ee_u32         ee_ptr_int;
typedef size_t         ee_size_t;
#define NULL ((void *)0)
#define align_mem(x) (void *)(4 + (((ee_ptr_int)(x)-1) & ~3))

#define CORETIMETYPE ee_u32
typedef ee_u32 CORE_TICKS;

#ifndef SEED_METHOD
#define SEED_METHOD SEED_VOLATILE
#endif

/* MEM_STACK: avoids needing malloc/heap support entirely. */
#ifndef MEM_METHOD
#define MEM_METHOD MEM_STACK
#endif

#ifndef MULTITHREAD
#define MULTITHREAD 1
#define USE_PTHREAD 0
#define USE_FORK    0
#define USE_SOCKET  0
#endif

#define MAIN_HAS_NOARGC 1
#define MAIN_HAS_NORETURN 1

extern ee_u32 default_num_contexts;

typedef struct CORE_PORTABLE_S
{
    ee_u8 portable_id;
} core_portable;

void portable_init(core_portable *p, int *argc, char *argv[]);
void portable_fini(core_portable *p);

#if !defined(PROFILE_RUN) && !defined(PERFORMANCE_RUN) \
    && !defined(VALIDATION_RUN)
#if (TOTAL_DATA_SIZE == 1200)
#define PROFILE_RUN 1
#elif (TOTAL_DATA_SIZE == 2000)
#define PERFORMANCE_RUN 1
#else
#define VALIDATION_RUN 1
#endif
#endif

int ee_printf(const char *fmt, ...);

#endif /* CORE_PORTME_H */
