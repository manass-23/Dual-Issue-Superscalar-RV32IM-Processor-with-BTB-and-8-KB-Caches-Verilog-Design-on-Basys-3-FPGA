# bench_collatz : total Collatz steps for the start values 1..60 (data dependent, hard to predict branches)
    li   x10, 1                # start value
    li   x11, 61
    li   x20, 0                # total steps
nextv:
    mv   x12, x10
step:
    li   x13, 1
    beq  x12, x13, done
    andi x14, x12, 1
    beqz x14, even
    slli x15, x12, 1
    add  x12, x12, x15
    addi x12, x12, 1           # 3n+1
    j    cnt
even:
    srli x12, x12, 1
cnt:
    addi x20, x20, 1
    j    step
done:
    addi x10, x10, 1
    blt  x10, x11, nextv
    ebreak
