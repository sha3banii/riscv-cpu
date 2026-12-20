# Directed M-extension program for gate-level lockstep: 200 iterations of
# all 8 M ops on xorshift operands (every 8th: divisor 0, -1 or a=-2^31),
# every result stored to data memory and folded into a checksum that a
# branch tests, so wrong data shows in both memory and the PC trace.
    .section .text
    .globl _start
_start:
    lui   x31, 0x80          # data base (dmem decodes modulo its size)
    li    x5, 0x12345679     # xorshift state a
    li    x6, 0x9e3779b9     # xorshift state b
    li    x29, 200           # iterations
    li    x15, 0             # checksum
    li    x28, 0             # store offset
loop:
    slli  x8, x5, 13
    xor   x5, x5, x8
    srli  x8, x5, 17
    xor   x5, x5, x8
    slli  x8, x5, 5
    xor   x5, x5, x8
    slli  x8, x6, 13
    xor   x6, x6, x8
    srli  x8, x6, 17
    xor   x6, x6, x8
    slli  x8, x6, 5
    xor   x6, x6, x8
    mv    x10, x5            # a
    mv    x11, x6            # b
    andi  x8, x29, 7
    bnez  x8, 1f
    li    x11, 0             # every 8th: divide by zero
1:  li    x9, 1
    bne   x8, x9, 2f
    li    x11, -1            # divide by -1 ...
    lui   x10, 0x80000       # ... of -2^31 (overflow case)
2:  li    x9, 2
    bne   x8, x9, 3f
    srai  x11, x11, 28       # small signed divisor
3:  mul    x12, x10, x11
    mulh   x13, x10, x11
    mulhsu x14, x10, x11
    mulhu  x16, x10, x11
    div    x17, x10, x11
    divu   x18, x10, x11
    rem    x19, x10, x11
    remu   x20, x10, x11
    add   x21, x31, x28
    sw    x12, 0(x21)
    sw    x13, 4(x21)
    sw    x14, 8(x21)
    sw    x16, 12(x21)
    sw    x17, 16(x21)
    sw    x18, 20(x21)
    sw    x19, 24(x21)
    sw    x20, 28(x21)
    addi  x28, x28, 32
    andi  x28, x28, 1023     # wrap in the 1KB SRAM
    add   x15, x15, x12
    xor   x15, x15, x13
    add   x15, x15, x14
    xor   x15, x15, x16
    add   x15, x15, x17
    xor   x15, x15, x18
    add   x15, x15, x19
    xor   x15, x15, x20
    bltz  x15, 4f            # data-dependent control flow
    addi  x15, x15, 3
4:  addi  x29, x29, -1
    bnez  x29, loop
    sw    x15, 0(x31)
done:
    j     done
