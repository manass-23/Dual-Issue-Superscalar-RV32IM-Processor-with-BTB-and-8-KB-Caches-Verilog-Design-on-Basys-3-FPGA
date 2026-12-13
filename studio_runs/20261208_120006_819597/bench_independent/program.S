# bench_independent : eight independent ALU operations per loop pass -> best case for dual issue
    li   x20, 300
loop:
    addi x1, x1, 1
    addi x2, x2, 2
    addi x3, x3, 3
    addi x4, x4, 4
    addi x5, x5, 5
    addi x6, x6, 6
    addi x7, x7, 7
    addi x8, x8, 8
    addi x20, x20, -1
    bnez x20, loop
    ebreak
