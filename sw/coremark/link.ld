/* link.ld for CoreMark on this project's RV32I core. Harvard-aware,
 * same overall split as riscv-arch-test-config/link.ld (separate
 * imem/dmem regions, matching this core's real separate physical
 * ports -- see that file's own header for the full reasoning), but
 * with standard GCC-produced section names (.text/.rodata/.data/.bss)
 * instead of riscv-arch-test's custom ones, since this is a normal
 * compiled C program, not an ACT4 test file.
 *
 * No Sail-overlap workaround needed here (unlike riscv-arch-test) --
 * there's no golden reference model involved in this build at all,
 * just our own toolchain and simulation, so IMEM/DMEM can both
 * legitimately start at their own 0x0 without any flat-address-space
 * tool getting confused by it. Kept at the same non-zero DMEM_ORIGIN
 * as riscv-arch-test anyway, purely so the existing elf_to_hex.py-
 * style extraction convention (imem sections low, dmem sections at a
 * fixed higher base) stays consistent across this project's two
 * separate toolchain pipelines.
 */
IMEM_ORIGIN = 0x00000000;
IMEM_LENGTH = 0x40000;   /* 256KB -- generous, same sizing already proven
                          * sufficient for riscv-arch-test's much larger
                          * self-checking ELFs */
DMEM_ORIGIN = 0x00080000;
DMEM_LENGTH = DEFINED(DMEM_SIZE) ? DMEM_SIZE : 0x10000;   /* 64KB -- CoreMark's own footprint (performance
                          * run TOTAL_DATA_SIZE=2000) plus stack plus the
                          * 64-byte reserved report region at the very
                          * top (see core_portme.c's portable_fini) */

STACK_SIZE = DEFINED(STACK) ? STACK : 0x2000; /* 8KB -- generous headroom above CoreMark's own
                      * documented ~4KB typical stack use */

OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
  imem (rx) : ORIGIN = IMEM_ORIGIN, LENGTH = IMEM_LENGTH
  dmem (rw) : ORIGIN = DMEM_ORIGIN, LENGTH = DMEM_LENGTH
}

SECTIONS
{
  /* .text.init (crt0.S's _start) must be placed first, explicitly --
   * discovered the hard way: GNU ld's plain *(.text) glob places input
   * sections in command-line/link order, not program order, so _start
   * ended up anywhere but address 0 the first time (iterate() from
   * core_main.c was there instead). This core's PC hardware-resets to
   * 0 with no ELF-entry-point mechanism (unlike a loader that reads
   * e_entry), so whatever's physically at address 0 is what actually
   * runs first -- ENTRY(_start) above only affects tools that read the
   * ELF header, not this core's own reset behavior. */
  .text 0x0 : { *(.text.init) *(.text) *(.text.*) } > imem

  . = DMEM_ORIGIN;
  .rodata . : { *(.rodata) *(.rodata.*) *(.srodata) *(.srodata.*) } > dmem
  .data   . : { *(.data) *(.data.*) *(.sdata) *(.sdata.*) } > dmem

  . = ALIGN(16);
  .bss . : {
    __bss_start = .;
    *(.sbss) *(.sbss.*) *(.bss) *(.bss.*) *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } > dmem

  . = ALIGN(16);
  __stack_bottom = .;
  . += STACK_SIZE;
  __stack_top = .;

  /* 0xFFC0-0xFFFF (the report region + halt word, see
   * core_portme.c's COREMARK_REPORT_BASE/COREMARK_HALT_ADDR) is
   * deliberately left unallocated by the linker -- the stack above
   * stops well short of it (8KB stack from a small DMEM_ORIGIN-based
   * __stack_bottom lands nowhere near the top 64KB-64 bytes of a
   * 64KB region), so nothing here needs to reserve it explicitly. */
  ASSERT(__stack_top <= DMEM_ORIGIN + DMEM_LENGTH - 0x40, "CoreMark's data+stack reaches into the reserved report region; shrink STACK_SIZE or grow DMEM_LENGTH")
}
