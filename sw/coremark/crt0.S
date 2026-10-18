.section .text.init
.globl _start
_start:
    la   sp, __stack_top
    call main
    # main() never actually returns (MAIN_HAS_NORETURN=1, and
    # portable_fini() already ends in its own infinite loop), but a
    # defensive self-loop costs nothing if it somehow did.
1:  j 1b
