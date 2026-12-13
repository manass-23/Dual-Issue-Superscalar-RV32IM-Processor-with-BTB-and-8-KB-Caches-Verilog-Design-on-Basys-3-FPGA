# t06_jump : JAL / JALR, calls and returns, link values, jump over code, computed jumps
    li   x10, 0
    jal  x1, f1              # call
    addi x10, x10, 1
    jal  x1, f2
    addi x10, x10, 1
    jal  x0, skip            # plain jump
    addi x10, x10, 1000
skip:
    la   x5, tgt
    jalr x6, x5, 0           # computed jump with link
    addi x10, x10, 1200
tgt:
    addi x10, x10, 10
    la   x7, tgt2
    jalr x8, x7, 4           # jump to tgt2 + 4
tgt2:
    addi x10, x10, 1500      # skipped by the +4
    addi x10, x10, 20
    # call inside a loop (return address predicted by the BTB)
    li   x20, 6
lp: jal  x1, f1
    addi x20, x20, -1
    bnez x20, lp
    # jalr to an address computed by arithmetic of the previous instruction (forwarded rs1)
    la   x9, f3
    addi x9, x9, 0
    jalr x1, x9, 0
    addi x10, x10, 3
    ebreak
f1: addi x10, x10, 100
    ret
f2: addi x10, x10, 200
    jr   x1
f3: addi x10, x10, 300
    ret
