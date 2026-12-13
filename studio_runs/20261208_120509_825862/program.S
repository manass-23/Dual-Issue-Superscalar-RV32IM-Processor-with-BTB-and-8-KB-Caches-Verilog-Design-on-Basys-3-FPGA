# wave_demo : one example of each pipeline event, for learning the waveform
#   dual issue, RAW split (hold register + rollback), load-use stall,
#   store in pipe B, forwarding, branch misprediction, MUL, EBREAK
    la   x10, buf            # x10 = address of buf (lui + addi)
    li   x1, 5               # independent pair -> dual issue
    li   x2, 7
    add  x3, x1, x2          # x3 = 12
    add  x4, x3, x1          # needs x3 from the instruction before -> RAW -> hold + rollback
    addi x5, x0, 1
    addi x6, x0, 2
    lw   x7, 0(x10)          # x7 = 100 (load, pipe A only)
    add  x8, x7, x1          # needs x7 from the load -> load-use
    addi x9, x0, 3
    sw   x8, 4(x10)          # store 105 (can go in pipe B)
    li   x11, 3              # loop counter
loop:
    addi x11, x11, -1
    bnez x11, loop           # taken 2 times, then not taken -> mispredictions
    mul  x12, x1, x2         # x12 = 35 (M extension, pipe A)
    add  x13, x12, x3        # x13 = 47 (forwarded from MUL)
    ebreak

    .data
buf: .word 100, 0

