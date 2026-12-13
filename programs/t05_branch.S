# t05_branch : every branch type taken / not taken, loops (predictor training), wrong-path squash
    li   x1, 5
    li   x2, -5
    li   x3, 5
    li   x10, 0
    beq  x1, x3, b1
    addi x10, x10, 100      # wrong path (skipped)
b1: bne  x1, x2, b2
    addi x10, x10, 200
b2: blt  x2, x1, b3
    addi x10, x10, 400
b3: bge  x1, x2, b4
    addi x10, x10, 800
b4: bltu x1, x2, b5          # 5 <u 0xfffffffb
    addi x10, x10, 1600
b5: bgeu x2, x1, b6
    addi x10, x10, 1900
b6: beq  x1, x2, bad         # not taken
    bne  x1, x3, bad         # not taken
    blt  x1, x2, bad
    bge  x2, x1, bad
    bltu x2, x1, bad
    bgeu x1, x2, bad
    addi x10, x10, 1         # reached: all not-taken branches fell through
    j    after
bad:
    addi x10, x10, 777
after:
    # wrong-path instructions that would corrupt state if they were not squashed
    li   x11, 0
    li   x12, 1
    la   x13, buf
    beq  x12, x12, sq1       # taken; the instructions behind it must not execute
    addi x11, x11, 100
    sw   x12, 0(x13)
sq1:
    bne  x12, x0, sq2        # taken, partner is a store in pipeline 1
    sw   x12, 4(x13)
    addi x11, x11, 200
sq2:
    lw   x14, 0(x13)
    lw   x15, 4(x13)
    # counted loop (backward branch, taken N-1 times)
    li   x20, 10
    li   x21, 0
lp1:
    add  x21, x21, x20
    addi x20, x20, -1
    bnez x20, lp1
    # nested loops
    li   x22, 4
    li   x23, 0
out:
    li   x24, 3
in_:
    addi x23, x23, 1
    addi x24, x24, -1
    bnez x24, in_
    addi x22, x22, -1
    bnez x22, out
    # alternating branch (hard for a 2-bit counter)
    li   x25, 12
    li   x26, 0
    li   x27, 0
alt:
    andi x28, x25, 1
    beqz x28, even
    addi x26, x26, 1
    j    cont
even:
    addi x27, x27, 1
cont:
    addi x25, x25, -1
    bnez x25, alt
    # two branches back to back
    li   x29, 1
    beq  x29, x0, nb1
    bne  x29, x0, nb2
    li   x30, 111
nb1:
nb2:
    li   x30, 222
    ebreak
    .data
buf:
    .word 0, 0
