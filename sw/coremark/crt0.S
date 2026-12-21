.section .text.init
.globl _start
_start:
    la   sp, __stack_top
    # Zero .bss: real SRAM powers up with random contents (simulation's
    # memories start at zero, which hid this until the chip build,
    # 2026-12-20). Byte stores: link.ld doesn't force .bss alignment.
    la   t0, __bss_start
    la   t1, __bss_end
2:  bgeu t0, t1, 3f
    sb   zero, 0(t0)
    addi t0, t0, 1
    j    2b
3:  call main
    # main() never actually returns (MAIN_HAS_NORETURN=1, and
    # portable_fini() already ends in its own infinite loop), but a
    # defensive self-loop costs nothing if it somehow did.
1:  j 1b
