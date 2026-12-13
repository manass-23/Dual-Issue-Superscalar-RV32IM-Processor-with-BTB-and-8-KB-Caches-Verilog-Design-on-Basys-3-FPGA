# t04_memory : byte / half / word accesses, sign and zero extension, stores in pipeline 1
    la   x1, buf
    li   x2, 0x80a1b2c3
    sw   x2, 0(x1)
    lw   x3, 0(x1)
    lb   x4, 0(x1)           # 0xc3 -> sign extended
    lb   x5, 1(x1)           # 0xb2
    lb   x6, 2(x1)           # 0xa1
    lb   x7, 3(x1)           # 0x80
    lbu  x8, 0(x1)
    lbu  x9, 3(x1)
    lh   x10, 0(x1)          # 0xb2c3 sign extended
    lh   x11, 2(x1)          # 0x80a1
    lhu  x12, 0(x1)
    lhu  x13, 2(x1)
    sb   x0, 1(x1)           # clear byte 1
    lw   x14, 0(x1)
    li   x15, 0x7e
    sb   x15, 3(x1)
    lw   x16, 0(x1)
    li   x17, 0xffff1234
    sh   x17, 2(x1)
    lw   x18, 0(x1)
    sh   x17, 0(x1)
    lw   x19, 0(x1)
    # stores that can sit in pipeline 1: ALU op followed by independent store
    addi x20, x0, 1
    sw   x20, 8(x1)
    addi x21, x0, 2
    sw   x21, 12(x1)
    addi x22, x0, 3
    sw   x22, 16(x1)
    sh   x22, 20(x1)
    sb   x22, 24(x1)
    lw   x23, 8(x1)
    lw   x24, 12(x1)
    lw   x25, 16(x1)
    lw   x26, 20(x1)
    lw   x27, 24(x1)
    # store/store and load/store pairs are never issued together (single memory port)
    sw   x20, 28(x1)
    sw   x21, 32(x1)
    lw   x28, 28(x1)
    sw   x22, 36(x1)
    lw   x29, 32(x1)
    lw   x30, 36(x1)
    ebreak
    .data
buf:
    .space 64
