# t08_halt : instructions behind EBREAK must never change the architectural state
    la   x1, buf
    li   x2, 11
    li   x3, 22
    sw   x2, 0(x1)
    addi x4, x2, 1
    ebreak
    sw   x3, 4(x1)           # must NOT execute
    addi x5, x0, 99          # must NOT execute
    sw   x3, 8(x1)
    sw   x3, 12(x1)
    ebreak
    .data
buf:
    .word 0, 0, 0, 0
