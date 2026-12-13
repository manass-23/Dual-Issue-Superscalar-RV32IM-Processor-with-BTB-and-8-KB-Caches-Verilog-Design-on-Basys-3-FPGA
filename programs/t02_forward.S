# t02_forward : forwarding from EX/MEM and MEM/WB of both pipelines, write-back bypass, pair splitting
    la   x31, buf             # data buffer (in .data, not at address 0)
    li   x1, 1
    li   x2, 2
    add  x3, x1, x2          # pair: independent li's before, this one depends on both
    add  x4, x3, x1          # RAW on previous instruction (cannot pair)
    add  x5, x4, x3          # needs x4 (EX/MEM) and x3 (MEM/WB)
    add  x6, x5, x4          # chain
    add  x7, x6, x5
    add  x8, x7, x6
    # independent pair followed by consumers of both results
    addi x9, x0, 10
    addi x10, x0, 20
    add  x11, x9, x10        # consumes lane A + lane B results of the previous pair
    add  x12, x10, x9
    sub  x13, x11, x12
    # same destination written twice in consecutive instructions (WAW)
    addi x14, x0, 1
    addi x14, x0, 2
    addi x14, x14, 3
    # WAW inside one pair then use
    addi x15, x0, 7
    addi x15, x0, 8
    add  x16, x15, x15
    # x0 as source after a write attempt
    addi x0, x1, 100
    add  x17, x0, x1
    add  x18, x0, x0
    # 3-deep bypass distance: producer, 2 filler, consumer
    addi x19, x0, 55
    addi x20, x0, 1
    addi x21, x0, 2
    add  x22, x19, x20
    addi x23, x0, 3
    addi x24, x0, 4
    addi x25, x0, 5
    add  x26, x19, x25       # producer 4 instrs earlier -> register file read
    # store data forwarded from the immediately preceding instruction
    addi x27, x0, 0x123
    sw   x27, 0(x31)
    addi x28, x0, 0x456
    nop
    sw   x28, 4(x31)
    lw   x29, 0(x31)
    lw   x30, 4(x31)
    ebreak

    .data
buf: .word 0, 0
