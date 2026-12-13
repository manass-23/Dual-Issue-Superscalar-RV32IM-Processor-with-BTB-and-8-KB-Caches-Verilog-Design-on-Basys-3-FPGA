# System subset: FENCE and FENCE.I are NOPs in this core; ECALL halts.
    addi x1, x0, 19
    fence
    addi x2, x1, 3
    fence.i
    addi x3, x2, 1
    ecall
    addi x4, x0, 99  # must not retire
    ebreak
