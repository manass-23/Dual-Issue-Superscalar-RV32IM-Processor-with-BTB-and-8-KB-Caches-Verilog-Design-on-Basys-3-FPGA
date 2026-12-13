# ============================================================================
#  fpga_demo.S - demonstration program for the Basys 3 board (it never halts)
#
#  Every pass of the main loop:
#    x11 = fib(40) mod 2^32 (iterative; independent instructions -> many dual-issue cycles)
#    x12 = sum of a 12 KB table (12 KB > 8 KB D-cache -> D-cache misses every pass)
#    x13 = x10 * 12345 / 7 (M extension)
#    x10 = x10 + 1        <- visible counter: set sw[4:0] = 01010 (x10), view 0
#    delay loop: one pass of the main loop = about 4.5 million cycles = 0.18 s at 25 MHz
#    (measured in simulation: the delay loop runs at 1.5 cycles per iteration)
#  Look at the counters with sw[7:5] (cycles, retired instructions, dual issue, cache misses ...).
#  Build:  python3 tools/rvasm.py fpga/fpga_demo.S -o fpga/fpga_demo  (then copy fpga_demo.hex to program.hex)
# ============================================================================
    .text
_start:
    li   sp, 0x10000
    li   x10, 0
    # fill the table once: table[i] = i
    la   x5, table
    li   x6, 3072                 # 3072 words = 12 KB
    li   x7, 0
fill:
    sw   x7, 0(x5)
    addi x5, x5, 4
    addi x7, x7, 1
    bne  x7, x6, fill

main_loop:
    # ---- fib(40)
    li   x1, 0
    li   x2, 1
    li   x3, 40
fib:
    add  x4, x1, x2
    mv   x1, x2
    mv   x2, x4
    addi x3, x3, -1
    bnez x3, fib
    mv   x11, x1
    # ---- sum of the table (D-cache misses)
    la   x5, table
    li   x6, 3072
    li   x12, 0
sum:
    lw   x7, 0(x5)
    addi x5, x5, 4
    add  x12, x12, x7
    addi x6, x6, -1
    bnez x6, sum
    # ---- M extension
    li   x8, 12345
    mul  x13, x10, x8
    li   x8, 7
    divu x13, x13, x8
    # ---- visible counter
    addi x10, x10, 1
    # ---- delay: 3,000,000 iterations x 1.5 cycles (about 0.18 s at 25 MHz)
    li   x9, 3000000
delay:
    addi x9, x9, -1
    bnez x9, delay
    j    main_loop

    .data
table:
    .space 12288
