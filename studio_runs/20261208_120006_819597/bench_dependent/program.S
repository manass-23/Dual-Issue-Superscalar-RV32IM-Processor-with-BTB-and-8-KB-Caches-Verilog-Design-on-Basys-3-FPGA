# bench_dependent : strictly serial dependency chain -> no instruction pair can be formed (IPC <= 1)
    li   x1, 1
    li   x2, 3
    li   x20, 300
loop:
    add  x1, x1, x2
    xor  x1, x1, x2
    add  x1, x1, x2
    sub  x1, x1, x2
    add  x1, x1, x1
    srli x1, x1, 1
    add  x1, x1, x2
    xor  x1, x1, x2
    addi x20, x20, -1
    bnez x20, loop
    ebreak
