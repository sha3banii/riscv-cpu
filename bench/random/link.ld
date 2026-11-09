/* Random co-simulation programs: this project's memory map (code at 0x0,
   data at 0x80000), with plain .text/.data sections. */
OUTPUT_ARCH("riscv")
ENTRY(_start)
SECTIONS
{
  .text 0x0 : { *(.text) }
  .data 0x80000 : { *(.data) }
}
