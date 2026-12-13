# bench_sort : bubble sort of 32 words (loads, stores, data dependent branches)
    la   x10, arr
    li   x11, 32               # n
    addi x12, x11, -1          # outer counter
outer:
    li   x13, 0                # i
    mv   x14, x10              # pointer
    mv   x15, x12              # inner counter
inner:
    lw   x16, 0(x14)
    lw   x17, 4(x14)
    ble  x16, x17, noswap
    sw   x17, 0(x14)
    sw   x16, 4(x14)
noswap:
    addi x14, x14, 4
    addi x15, x15, -1
    bnez x15, inner
    addi x12, x12, -1
    bnez x12, outer
    lw   x20, 0(x10)           # smallest
    lw   x21, 124(x10)         # largest
    ebreak
    .data
arr:
    .word 654, 114, 25, 759, 281, 250, 228, 142, 754, 104, 692, 758, 913, 558, 89, 604, 432, 32, 30, 95, 223, 238, 517, 616, 27, 574, 203, 733, 665, 718, 558, 429
