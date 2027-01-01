/* link.ld for this project's RV32I core.
 *
 * Harvard-aware, unlike the standard single-"ram"-region template most
 * DUTs (including PicoRV32) use: imem_pipelined.sv and dmem.sv are two entirely
 * separate modules with two separate address spaces (a fetch always
 * goes to imem via the PC, a load/store always goes to dmem via
 * alu_result -- there is no shared decoder checking address ranges,
 * so both regions can legitimately start at 0x0 without conflict).
 * Code (.text.init/.text.rvtest/.text.rvmodel) goes in imem; data
 * (.rodata/.data/.bss/stack/signature) goes in dmem.
 *
 * dmem's LENGTH below is deliberately 8 bytes short of dmem.sv's real
 * capacity -- that gap is reserved for RVMODEL_HALT_ADDR, see
 * rvmodel_macros.h.
 *
 * That real capacity is 32KB here, NOT the 1024 bytes dmem.sv defaults
 * to everywhere else in this project: a single self-checking ACT test
 * file needs several KB just for its baked-in signature data plus
 * stack (the first real attempt overflowed a 1016-byte budget by
 * 6664 bytes on I-lui-00 alone). This is legitimate, not a hack --
 * riscv-arch-test tests instruction SEMANTICS, which doesn't depend
 * on real memory size at all; a bigger simulated memory here is
 * purely compliance-testing infrastructure, same spirit as using a
 * real SRAM macro for the chip being a separate,
 * ASIC-specific concern from what simulation needs. core_pipelined.sv's
 * DMEM_DEPTH_BYTES parameter (added alongside this config) defaults
 * to dmem.sv's normal 1024 everywhere else; only this testbench
 * overrides it to match DMEM_LENGTH below.
 */
/* DMEM_ORIGIN is 0x1000, not 0x0: Sail (and any standard ELF tool) uses
 * one flat, unified address space -- it has no notion of our two
 * physically-separate ports, so imem and dmem both starting at 0x0
 * would look like code and data OVERLAP from its point of view, which
 * would corrupt the golden-value computation. On real hardware this
 * is harmless either way: dmem.sv only looks at addr_i's low 10 bits
 * (its own ADDR_BITS, see dmem.sv's indexing), so address 0x1000 and
 * address 0x0 land on the exact same internal byte -- 0x1000 is a
 * multiple of 1024, so every address in dmem's range still truncates
 * consistently, preserving all the relative offsets the linker/test
 * program compute. This is purely about keeping Sail's flat view
 * non-overlapping; it changes nothing about what the real core does. */
IMEM_ORIGIN = 0x00000000;
/* 256KB, not imem_pipelined.sv's normal 1024-byte depth: a self-checking test's
 * actual compiled code varies a lot by instruction (I-jal-00's alone
 * needed over 128KB -- far more than I-add-00's or I-lui-00's), so
 * this is generously sized rather than tuned to any one test. Same
 * "compliance-testing infrastructure, not a hardware target"
 * reasoning as DMEM_LENGTH below -- core_pipelined.sv's IMEM_DEPTH_BYTES
 * parameter is overridden to match, only for this testbench. */
IMEM_LENGTH = 0x40000;
/* 0x10000, not 0x1000: now that IMEM_LENGTH is 0x8000, DMEM_ORIGIN
 * must be at or past 0x8000 too, or dmem would overlap imem in Sail's
 * flat view again. 0x10000 is a clean multiple of both regions'
 * sizes, keeping the truncation-consistency property from the
 * comment above intact. */
DMEM_ORIGIN = 0x00080000;  /* past IMEM_LENGTH's new 256KB end */
DMEM_LENGTH = 0xFFF8;      /* 64KB minus the 8-byte halt reserve -- I-add-00's
                            * signature (SIGUPD_COUNT=402) alone overflowed
                            * 32KB by 5624 bytes; other tests in the suite
                            * may need more still, so this has real headroom */
TEST_BASE = IMEM_ORIGIN;
NUM_HARTS = 1;

STACK_SIZE = 0x400; /* 1KB -- dmem has real room now */

OUTPUT_ARCH( "riscv" )
ENTRY(rvtest_entry_point)

MEMORY
{
  imem (rx) : ORIGIN = IMEM_ORIGIN, LENGTH = IMEM_LENGTH
  dmem (rw) : ORIGIN = DMEM_ORIGIN, LENGTH = DMEM_LENGTH
}

PROVIDE(__stack_size = STACK_SIZE);
PROVIDE(__num_harts = NUM_HARTS);

SECTIONS
{
  ASSERT(TEST_BASE >= ORIGIN(imem) && TEST_BASE < ORIGIN(imem) + LENGTH(imem), "TEST_BASE is outside imem")

  .text.init   TEST_BASE : { *(.text.init) } > imem
  .text.rvtest . : { *(.text.rvtest) *(.text.rvtest.*) } > imem
  /* Save imem's location counter before switching to dmem below --
   * `.` is one global counter across the whole script, not per
   * region, so without this, the later ". = __imem_code_end" restore
   * (needed for .text.rvmodel, which must go back in imem) would have
   * nothing to restore to. Resetting straight to "0" here (instead of
   * DMEM_ORIGIN) was the actual bug on the first attempt: every dmem
   * section ended up placed at address 0, outside dmem's real
   * [DMEM_ORIGIN, DMEM_ORIGIN+DMEM_LENGTH) range entirely. */
  __imem_code_end = .;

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
  . += __stack_size * __num_harts;
  __stack_top = .;

  /* .text.rvmodel is DUT-specific CODE (RVMODEL_HALT_PASS/FAIL etc.),
   * so it belongs in imem, not dmem -- the one real departure from the
   * standard single-region template's section ordering, forced by the
   * Harvard split. It still comes after .text.rvtest within imem,
   * same relative ordering the framework asks for -- restoring `.` to
   * __imem_code_end (saved above) rather than leaving it wherever the
   * dmem sections left it is what makes that actually true. */
  . = __imem_code_end;
  .text.rvmodel . : { *(.text.rvmodel) *(.text.rvmodel.*) *(.text) *(.text.*) } > imem

  ASSERT(__stack_top <= ORIGIN(dmem) + LENGTH(dmem), "ACT data/stack exceeds dmem; increase DMEM_LENGTH (and the matching memory.regions entry in sail.json) -- or shrink STACK_SIZE")
}
