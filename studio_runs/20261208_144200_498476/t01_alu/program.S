# t01_alu : every ALU instruction with corner-case operands (dual-issue friendly mix)
    li   x1, 0x7fffffff
    li   x2, 0x80000000
    li   x3, -1
    li   x4, 1
    li   x5, 0x12345678
    li   x6, 31
    add  x10, x1, x4          # overflow wrap
    sub  x11, x2, x4
    sub  x12, x0, x4
    and  x13, x5, x3
    or   x14, x5, x2
    xor  x15, x5, x3
    sll  x16, x5, x6
    srl  x17, x2, x6
    sra  x18, x2, x6
    slt  x19, x2, x1          # signed: -2^31 < 2^31-1
    sltu x20, x2, x1          # unsigned: 2^31 > 2^31-1
    slt  x21, x3, x0
    sltu x22, x3, x0
    slti x23, x3, -1
    sltiu x24, x3, -1
    slti x25, x4, 2
    sltiu x26, x0, 1
    addi x27, x5, -2048
    addi x28, x5, 2047
    andi x29, x5, 0x7ff
    ori  x30, x5, -1
    xori x31, x5, -1
    slli x10, x5, 1
    slli x11, x5, 31
    srli x12, x2, 1
    srai x13, x2, 1
    srai x14, x2, 31
    srli x15, x3, 31
    lui  x16, 0xfffff
    lui  x17, 0x12345
    auipc x18, 0
    auipc x19, 1
    auipc x20, 0xfffff
    addi x0, x0, 5            # write to x0 must be ignored
    add  x21, x0, x0
    add  x22, x1, x0
    sub  x23, x0, x2
    sll  x24, x4, x3          # shift amount uses low 5 bits only (x3 = -1 -> 31)
    srl  x25, x2, x3
    sra  x26, x2, x3
    ebreak
