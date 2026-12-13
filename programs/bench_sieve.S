# bench_sieve : sieve of Eratosthenes up to 500 (byte stores/loads, nested loops), counts the primes
    la   x10, flags
    li   x11, 500
    li   x12, 2                # candidate p
    li   x20, 0                # prime counter
outer:
    add  x13, x10, x12
    lbu  x14, 0(x13)
    bnez x14, next             # already crossed out
    addi x20, x20, 1
    add  x15, x12, x12         # m = 2p
mark:
    bgt  x15, x11, next
    add  x13, x10, x15
    li   x14, 1
    sb   x14, 0(x13)
    add  x15, x15, x12
    j    mark
next:
    addi x12, x12, 1
    ble  x12, x11, outer
    ebreak
    .data
flags:
    .space 512
