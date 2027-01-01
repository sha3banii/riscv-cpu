// The whole chip's gates, in about 2ms of simulated time (gates.py): soc_smoke.S loaded from flash and run, then keyword
// spotting, which gates.py puts straight into our memories. Reports by writing to an unused address of ours, not over
// the UART, whose text alone takes 33ms.
#include <firmware_apis.h>
#include "fast_flash.h"
#include "prog_image.h"
#define OURS(a) ((volatile unsigned *)(0x30000000 + (a)))
#define REPORT(v) (*OURS(0x10) = (v))

static void run(int words) {
    unsigned st;
    *OURS(0) = 1;
    do st = *OURS(4); while (!(st & 2));         // done; the test's own time limit ends a hang
    *OURS(0) = 0;
    REPORT(st); REPORT(*OURS(8));
    for (int i = 0; i < words; i++) REPORT(OURS(0x2FFC0)[i]);
}
void main() {
    User_enableIF();
    *OURS(0) = 0;
    fast_flash(prog_imem);
    for (int i = 0; i < PROG_IMEM_WORDS; i++) OURS(0x10000)[i] = prog_imem[i];
    unsigned bad = 0;
    for (int i = 0; i < PROG_IMEM_WORDS; i++) bad |= OURS(0x10000)[i] ^ prog_imem[i];
    REPORT(bad);
    run(6);
    REPORT(0x4C4F4144);                          // gates.py loads now
    REPORT(*OURS(0x10000)); REPORT(*OURS(0x20000)); REPORT(*OURS(0x22004));    // did it put them where we see them?
    run(2);
    for (;;) {}
}
