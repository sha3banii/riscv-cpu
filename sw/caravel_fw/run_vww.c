// Caravel management-core firmware for visual wake words (bench/vww) on the design with 4KB + 64KB of memory: loads
// the program and the network once, then writes each image in 12 parts of 8 rows and runs our core after each part.
// The images are plain RGB, row by row. vww_image.h comes from bench/caravel/vww/image.py.
// The management GPIO ends at 1 if every answer is right.
#include <firmware_apis.h>
#include "fast_flash.h"
#include "vww_image.h"
#define OURS(a) ((volatile unsigned *)(0x30000000 + (a)))
#define CTRL   OURS(0)
#define STATUS OURS(4)
#define IMEM   OURS(0x10000)
#define DATA(a) OURS(0x20000 + (a))

static void copy(volatile unsigned *d, const unsigned *s, int n) {
    for (const unsigned *e = s + n; s != e; ) *d++ = *s++;
}
// The next rows of an image, up to 8: two rows to a block, in columns of 8 bytes after the row kept from before.
// In RAM: the management core's instruction cache is too small, and every instruction fetched from the flash
// interrupts the reading of the image.
static __attribute__((noinline, section(".data.code"))) const unsigned *copy_rows(const unsigned *s, int rows) {
    volatile unsigned *block = DATA(XA + 8);
    for (int j = 0; j < rows; j++) {
        volatile unsigned *d = block;
        if (j & 1) { d += 2; block += XJ / 4; }
        for (int b = 0; b < 36; b++, d += 6, s += 2) { d[0] = s[0]; d[1] = s[1]; }
    }
    return s;
}
void main() {
    ManagmentGpio_write(0);
    ManagmentGpio_outputEnable();
    User_enableIF();
    fast_flash(prog_imem);
    *CTRL = 0;                                             // our core in reset: the memories are ours
    copy(IMEM, prog_imem, PROG_IMEM_WORDS);
    copy(DATA(0), prog_dmem, PROG_DMEM_WORDS);
    for (int i = 0; i < PROG_REST; i++) *DATA(prog_rest[i][0]) = prog_rest[i][1];
    const unsigned *(*volatile rows)(const unsigned *, int) = copy_rows;   // too far for a direct call
    int bad = 0;
    for (int i = 0; i < PROG_IMEM_WORDS; i += 61) bad |= IMEM[i] ^ prog_imem[i];
    for (int i = 0; i < PROG_DMEM_WORDS; i += 611) bad |= *DATA(4 * i) ^ prog_dmem[i];

    const unsigned *s = images[0];
    for (int k = 0; k < IMAGES; k++) {
        copy(DATA(XS), s, 72); s += 72;                    // image row 0
        for (int part = 0; part < 12; part++) {
            s = rows(s, part < 11 ? 8 : 7);
            *CTRL = 1;
            unsigned st;
            while (!((st = *STATUS) & 2)) {}
            *CTRL = 0;
            bad |= st & 12;
        }
        bad |= (*DATA(0xFFC0) ^ want[k]) & 0xFFFF;
    }
    if (!bad) ManagmentGpio_write(1);
    for (;;) {}
}
