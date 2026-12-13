# t03_loaduse : load-use hazards (slot 0 and slot 1), store data from a load, back-to-back loads
    la   x1, vals
    lw   x2, 0(x1)
    add  x3, x2, x2          # load-use, stall 1 cycle
    lw   x4, 4(x1)
    nop
    add  x5, x4, x4          # distance 2: forwarded from MEM/WB
    lw   x6, 8(x1)
    addi x7, x0, 1
    add  x8, x6, x7          # in slot 1 of the pair behind the load? (depends on load)
    lw   x9, 0(x1)
    lw   x10, 4(x1)          # back-to-back loads
    add  x11, x9, x10
    lw   x12, 8(x1)
    sw   x12, 12(x1)         # store whose DATA comes from the load
    lw   x13, 12(x1)         # load right after the store to the same address
    lw   x14, 16(x1)
    addi x15, x0, 3
    addi x16, x14, 1         # independent op pairs with... dependent op waits
    lw   x17, 0(x1)
    lw   x18, 4(x17)         # load whose ADDRESS comes from a load (x17 = vals[0] = 0 -> address 4)
    beq  x13, x13, tgt       # branch right after loads, operands loaded earlier
    addi x19, x0, 99
tgt:
    lw   x20, 8(x1)
    beq  x20, x6, same       # branch operand comes straight from a load (stall then compare)
    addi x21, x0, 1
same:
    lw   x22, 20(x1)         # x22 = address of label 'jt' (stored in the data image)
    jalr x0, x22, 0          # jump target comes straight from a load (stall, then jump)
    addi x23, x0, 77         # skipped
jt: addi x24, x0, 88
    ebreak
    .data
vals:
    .word 0, 0x11111111, 0x22222222, 0, 0x33333333, jt
