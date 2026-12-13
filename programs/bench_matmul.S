# bench_matmul : C = A * B for 6x6 integer matrices (uses the M extension: mul)
    la   x10, matA
    la   x11, matB
    la   x12, matC
    li   x13, 0                # i
iloop:
    li   x14, 0                # j
jloop:
    li   x15, 0                # k
    li   x16, 0                # acc
kloop:
    # A[i][k]
    slli x5, x13, 2
    slli x6, x13, 1
    add  x5, x5, x6            # 6*i
    add  x5, x5, x15
    slli x5, x5, 2
    add  x5, x5, x10
    lw   x7, 0(x5)
    # B[k][j]
    slli x6, x15, 2
    slli x8, x15, 1
    add  x6, x6, x8            # 6*k
    add  x6, x6, x14
    slli x6, x6, 2
    add  x6, x6, x11
    lw   x9, 0(x6)
    mul  x7, x7, x9
    add  x16, x16, x7
    addi x15, x15, 1
    li   x17, 6
    blt  x15, x17, kloop
    # C[i][j] = acc
    slli x5, x13, 2
    slli x6, x13, 1
    add  x5, x5, x6
    add  x5, x5, x14
    slli x5, x5, 2
    add  x5, x5, x12
    sw   x16, 0(x5)
    addi x14, x14, 1
    li   x17, 6
    blt  x14, x17, jloop
    addi x13, x13, 1
    blt  x13, x17, iloop
    lw   x20, 0(x12)
    lw   x21, 140(x12)
    ebreak
    .data
matA:
    .word -5, -1, -5, -2, 8, 8, -1, 9, 4, 9, 3, 2, -2, -5, 7, 6, -7, -8, -6, -5, -4, 4, -7, 3, 3, 5, 7, -1, 8, -9, -6, 8, -1, 1, -6, 0
matB:
    .word 4, -4, 5, -9, -1, 7, -4, 7, -6, 0, 7, -3, -5, 2, -4, 8, 7, -9, 1, 6, -9, -6, 2, 0, -2, -8, -2, 9, -7, -7, 6, -7, 8, -5, -5, 6
matC:
    .space 144
