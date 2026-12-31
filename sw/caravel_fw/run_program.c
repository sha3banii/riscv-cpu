// Caravel management-core firmware: load a program into our RISC-V core's
// memories over Wishbone, run it, and report the result over the UART.
// Built with caravel_mgmt_soc_litex's firmware APIs (the cocotb flow).
// The program image comes from prog_image.h (gen_image.py).
//
// Our Wishbone map (offsets from 0x3000_0000, see rtl/riscv_soc.sv):
//   word 0 CTRL (bit 0 run), word 1 STATUS (bit 1 done, bit 2 fail,
//          bit 3 a load or store crossed a word boundary),
//   words 2-3 CYCLES; 0x1_0000 instruction memory, 0x2_0000 data memory.
// USER_writeWord/USER_readWord take a *word* offset.
#include <firmware_apis.h>
#include "fast_flash.h"
#include "prog_image.h"

#define CTRL      0
#define STATUS    1
#define CYC_LO    2
#define CYC_HI    3
#define IMEM_WORD (0x10000 / 4)
#define DMEM_WORD (0x20000 / 4)
#define REPORT_WORD (DMEM_WORD + 0xFFC0 / 4)   // CoreMark's result words

static void print_hex(unsigned int v) {
    char s[11] = "0x00000000";
    for (int i = 0; i < 8; i++) {
        unsigned int d = (v >> (28 - 4 * i)) & 0xF;
        s[2 + i] = d < 10 ? '0' + d : 'a' + d - 10;
    }
    print(s);
}

void main() {
    // GPIO 6: UART TX (management); GPIO 16: our "done" output.
    ManagmentGpio_write(0);
    ManagmentGpio_outputEnable();
    GPIOs_configure(6, GPIO_MODE_MGMT_STD_OUTPUT);
    GPIOs_configure(16, GPIO_MODE_USER_STD_OUTPUT);
    GPIOs_loadConfigs();
    UART_enableTX(1);
    User_enableIF();

    // 1. Hold the core in reset and load the program.
    fast_flash(prog_imem);
    USER_writeWord(0, CTRL);
    for (int i = 0; i < PROG_IMEM_WORDS; i++) USER_writeWord(prog_imem[i], IMEM_WORD + i);
    for (int i = 0; i < PROG_DMEM_WORDS; i++) USER_writeWord(prog_dmem[i], DMEM_WORD + i);
    int bad = 0;
    for (int i = 0; i < PROG_IMEM_WORDS; i += 61)
        if ((unsigned int)USER_readWord(IMEM_WORD + i) != prog_imem[i]) bad++;
    if (bad) { print("load verify FAILED\n"); return; }
    ManagmentGpio_write(1);            // loaded (a testbench can watch this)

    // 2. Run until the program stores its halt word.
    USER_writeWord(1, CTRL);
    while (!(USER_readWord(STATUS) & 2)) {}

    // 3. Stop the core (memory is accessible only then; done, fail and the
    //    cycle count are kept), then report.
    USER_writeWord(0, CTRL);
    int st = USER_readWord(STATUS);
    print(st & 4 ? "program FAILED" : "program done");
    if (st & 8) print(", MISALIGNED ACCESS (results wrong)");
    print(", cycles ");
    print_hex(USER_readWord(CYC_HI)); print(" "); print_hex(USER_readWord(CYC_LO));
    print("\nresult words:");
    for (int k = 0; k < 6; k++) { print(" "); print_hex(USER_readWord(REPORT_WORD + k)); }
    print("\n");
    ManagmentGpio_write(0);            // finished
}
