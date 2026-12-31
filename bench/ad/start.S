.section .text.init
.globl _start
#ifndef STACK
#define STACK 0x8B000
#endif
_start: li sp, STACK
    call main
