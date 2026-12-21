# Short program for the full-chip Caravel simulation: results the
# firmware reads back (data memory 0xFFC0.., where it reads CoreMark's) and
# the halt word. Expected values are computed in soc_smoke.py.
    .section .text
    .globl _start
_start:
    lui   x5, 0x10
    addi  x5, x5, -64        # x5 = 0xFFC0 (report words)
    li    x1, 0
    li    x2, 1
    li    x3, 101
1:  add   x1, x1, x2         # sum 1..100
    addi  x2, x2, 1
    bne   x2, x3, 1b
    sw    x1, 0(x5)
    li    x6, 1234
    li    x7, 5678
    mul   x8, x6, x7
    sw    x8, 4(x5)
    li    x6, 1000000
    li    x7, 7
    divu  x8, x6, x7
    sw    x8, 8(x5)
    li    x6, -100
    rem   x8, x6, x7
    sw    x8, 12(x5)
    lui   x6, 0x80000
    mulh  x8, x6, x6
    sw    x8, 16(x5)
    li    x6, 5
    div   x8, x6, x0         # divide by zero: all ones
    sw    x8, 20(x5)
    li    x9, 0xC001C0DE
    sw    x9, 56(x5)         # 0xFFF8: halt word
2:  j     2b
