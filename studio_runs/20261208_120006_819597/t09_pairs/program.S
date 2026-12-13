# t09_pairs : instruction-pair formation corner cases (hold register / rollback)
    li   x1, 1
    li   x2, 2
    # (a) dependent pair in the middle of independent code
    addi x3, x0, 3
    addi x4, x0, 4
    add  x5, x3, x4
    add  x6, x5, x5
    addi x7, x0, 7
    addi x8, x0, 8
    # (b) long dependent chain, then independent code again
    addi x9, x0, 1
    add  x9, x9, x9
    add  x9, x9, x9
    add  x9, x9, x9
    add  x9, x9, x9
    addi x10, x0, 10
    addi x11, x0, 11
    addi x12, x0, 12
    addi x13, x0, 13
    # (c) load / branch / jump in the second slot
    la   x20, buf
    addi x14, x0, 14
    lw   x15, 0(x20)
    addi x16, x0, 16
    beq  x16, x0, never
    addi x17, x0, 17
    jal  x0, over
    addi x17, x0, 99
over:
    addi x18, x0, 18
    # (d) store / load / store sequences with one memory port
    sw   x1, 4(x20)
    addi x19, x0, 19
    sw   x2, 8(x20)
    lw   x21, 4(x20)
    sw   x21, 12(x20)
    addi x22, x0, 22
    # (e) ecall-like serialisation is not used here; x0 destinations
    addi x0, x0, 0
    addi x0, x1, 1
    add  x23, x0, x1
    lw   x0, 0(x20)
    add  x24, x0, x2
    # (f) two branches/jumps in consecutive slots
    beq  x1, x2, never
    bne  x1, x2, next1
never:
    addi x25, x0, 111
next1:
    jal  x0, next2
    jal  x0, never
next2:
    addi x26, x0, 26
    ebreak
    .data
buf:
    .word 5, 0, 0, 0
