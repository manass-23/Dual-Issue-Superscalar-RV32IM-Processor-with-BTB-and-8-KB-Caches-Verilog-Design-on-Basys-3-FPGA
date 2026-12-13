# t07_muldiv : RV32M corner cases (executed as NOPs when the core is built without the M extension)
    li   x1, 7
    li   x2, -3
    li   x3, 0x80000000
    li   x4, -1
    li   x5, 0
    li   x6, 0x12345678
    li   x7, 0xfffff
    mul    x10, x1, x2
    mulh   x11, x2, x2
    mulhsu x12, x2, x1
    mulhu  x13, x2, x1
    mulh   x14, x3, x3
    mulhu  x15, x3, x3
    mul    x16, x6, x7
    mulh   x17, x6, x7
    div    x18, x1, x2
    divu   x19, x1, x2
    rem    x20, x1, x2
    remu   x21, x1, x2
    div    x22, x3, x4          # overflow: -2^31 / -1
    rem    x23, x3, x4
    div    x24, x1, x5          # divide by zero
    divu   x25, x1, x5
    rem    x26, x1, x5
    remu   x27, x1, x5
    div    x28, x2, x1
    rem    x29, x2, x1
    add    x30, x28, x29        # consumer of a divide result right after
    div    x31, x6, x7
    addi   x8, x31, 1           # dependent op behind a divide
    mul    x9, x8, x8
    mul    x9, x9, x9
    ebreak
