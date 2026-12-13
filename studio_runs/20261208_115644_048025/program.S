# bench_fib : iterative Fibonacci (mod 2^32), repeated 100 times
    li   x20, 100
outer:
    li   x1, 0
    li   x2, 1
    li   x3, 40
inner:
    add  x4, x1, x2
    mv   x1, x2
    mv   x2, x4
    addi x3, x3, -1
    bnez x3, inner
    addi x20, x20, -1
    bnez x20, outer
    la   x5, result
    sw   x1, 0(x5)
    ebreak

    .data
result: .word 0

