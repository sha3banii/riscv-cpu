/* Keyword spotting with the accelerator, on 16KB + 48KB. The accelerator makes two memory
 * accesses per cycle if they go to different 8KB pairs of banks: its port A reads weights
 * or depthwise inputs, port B writes outputs and reads parameters. So every layer's weights
 * and its parameters are in different pairs, and so are the two activation buffers:
 *   0x0000, 0x2000  weights of the pointwise layers
 *   0x4000          all other weights; the pointwise layers' parameters
 *   0x6000          the other parameters, the program's own data, stack; from 0x7C00 the
 *                   test bench's mailbox (tb_kws_accel.sv)
 *   0x8000, 0xA000  buffers, 8000 bytes each; above the second (0xBF40) the doorbell and
 *                   the result words, which the program knows as 0xFFBC-0xFFFF
 * A different layout is slower, never wrong. */
OUTPUT_ARCH("riscv")
ENTRY(_start)
MEMORY {
  imem (rx) : ORIGIN = 0x00000, LENGTH = 16K
  p0 (rw)   : ORIGIN = 0x80000, LENGTH = 8K
  p1 (rw)   : ORIGIN = 0x82000, LENGTH = 8K
  p2 (rw)   : ORIGIN = 0x84000, LENGTH = 8K
  p3 (rw)   : ORIGIN = 0x86000, LENGTH = 7K
  p4 (rw)   : ORIGIN = 0x88000, LENGTH = 8K
  p5 (rw)   : ORIGIN = 0x8A000, LENGTH = 8K - 0xC0
}
SECTIONS {
  .text 0x0 : { *(.text.init) *(.text) *(.text.*) } > imem
  .w0 : { *(.rodata.st_pw0) *(.rodata.st_pw1) } > p0
  .w1 : { *(.rodata.st_pw2) *(.rodata.st_pw3) } > p1
  .w2 : { *(.rodata.st_*) *(.rodata.pr_pw*) } > p2
  .rodata : {
    *(.rodata.pr_*) *(.rodata) *(.rodata.*) *(.srodata) *(.srodata.*)
    *(.data) *(.data.*) *(.sdata) *(.sdata.*)
  } > p3
  .buf_b (NOLOAD) : { *(.bss.buf_b) } > p4
  .buf_a (NOLOAD) : { *(.bss.buf_a) } > p5
  .bss (NOLOAD) : ALIGN(16) {
    __bss_start = .;
    *(.sbss) *(.sbss.*) *(.bss) *(.bss.*) *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } > p3
  __stack_top = ORIGIN(p3) + LENGTH(p3);
  ASSERT(__bss_end + 0x400 <= __stack_top, "less than 1KB left for the stack")
}
