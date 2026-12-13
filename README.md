# Dual-Issue Superscalar RV32IM Processor on Basys 3 FPGA

A 2-way in-order superscalar RISC-V (RV32IM) processor written in Verilog.
It has a branch predictor (BTB), 8 KB instruction and data caches, and a JTAG debug link.
It was simulated with Icarus Verilog and Vivado, and it runs on a Digilent Basys 3 board (Artix-7 XC7A35T).

The design follows the paper by Gokulan T., Muraleedharan and Varghese, *Euromicro DSD 2020* (dual-pipeline superscalar RISC-V).

## Features

| Part | What it does |
|---|---|
| ISA | RV32IM (integer base + multiply/divide) |
| Pipeline | 5 stages, 2 pipes, in-order issue |
| Pipe A | Runs every instruction (ALU, load, store, branch, multiply/divide) |
| Pipe B | Runs only ALU instructions, LUI/AUIPC and stores |
| Issue unit | Checks for hazards, issues 1 or 2 instructions per cycle, has a hold register and rollback |
| Forwarding | From EX/MEM and MEM/WB of both pipes |
| Hazards | Load-use stall of 1 cycle; branch misprediction costs 2 cycles |
| Branch predictor | 16-entry BTB with 2-bit counters |
| Caches | 8 KB 2-way I-cache and D-cache, 32-byte blocks, write-back D-cache |
| Cache miss | The pipeline waits about 14 cycles |
| Counters | Cycles, instructions, dual-issue cycles, mispredictions, cache misses |
| Board | Basys 3: seven-segment display, LEDs, switches, JTAG (VIO + ILA) |

**Not included on purpose:** F/D/A extensions, FPU, TLB and virtual memory, interrupts, ECC, full CSR set, Linux support, out-of-order execution.

## Results

### Simulation
- 1,557 of 1,557 test programs pass (single-issue and dual-issue).
- Dual issue is 1.65x faster than single issue.
- The branch predictor gives about 1.29x. The caches cost about 1.06x.

| Program | IPC (dual) | IPC (single) | Speed-up |
|---|---|---|---|
| bench_independent | 1.634 | 0.988 | 1.65x |
| bench_dependent | 1.098 | 0.988 | 1.11x |
| t05_branch | 0.557 | 0.492 | 1.13x |
| t01_alu | 0.383 | 0.338 | 1.13x |
| wave_demo | 0.297 | 0.286 | 1.04x |
| bench_fib | 1.631 | - | - |

`bench_fib` (Fibonacci in nested loops): 12,570 cycles, 20,505 instructions, 8,304 dual-issue cycles. Result x1 = 0x06197ECB (Fibonacci 40 = 102,334,155). Run time at 25 MHz: 502.8 us.

### FPGA (Vivado 2026.1, Basys 3, 25 MHz core clock)

| Item | Value |
|---|---|
| LUTs | 16,632 (79.96%) |
| Flip-flops | 11,364 (27.32%) |
| Block RAM | 23.5 (47%) |
| DSP | 4 |
| Setup slack (WNS) | +7.678 ns |
| Hold slack (WHS) | +0.016 ns |
| Failing paths | 0 |
| Max clock (estimate) | about 30.9 MHz |
| Power | 0.230 W |

The slowest path is the reset net (`rst_reg` to the register file reset pins). It is 98.6% wire delay and has 0 logic levels, so it is not processor logic.

## Folder structure

```
src/rtl/        Processor RTL (pipelines, issue unit, caches, BTB, register file, ...)
src/fpga/       Basys 3 top level, clock generator, 7-segment driver, debounce
src/memory/     program.mem (the program loaded into the I-cache memory)
src/constrs/    basys3.xdc (pin and clock constraints)
src/sim/        Testbenches (tb_fib.v, tb_studio_suite.v, tb_soc.v, ...)
programs/       Assembly programs (.S) and ready .mem files
studio/         Python "Studio" app for the JTAG debug link
reports/        Timing, utilization, power, DRC reports
studio_build/   Bitstream (.bit) and probe file (.ltx)
FINAL_BUILD.tcl One-command Vivado flow
PROGRAM_BOARD.tcl  Program the board
REPORTS.tcl     Write all reports
ipc_report.py   Print IPC tables from the simulation logs
```

## How to build (Vivado)

1. Install Vivado (tested with 2026.1; the free BASIC licence is enough).
2. Open a Vivado Tcl shell, or a terminal with Vivado in PATH, and run:
   ```
   vivado -mode batch -source FINAL_BUILD.tcl
   ```
   The script makes the project, runs the `tb_fib` and `tb_studio_suite` simulations (each must pass), then runs synthesis, implementation and the bitstream. The `.bit` file goes to `studio_build/`.
3. Program the board (connect Basys 3 by USB):
   ```
   vivado -mode batch -source PROGRAM_BOARD.tcl
   ```
4. Run `python ipc_report.py` to print the IPC tables from the simulation logs.

## How to run another program

Copy a `.mem` file from `programs/` over `src/memory/program.mem`, then build again.
`program_bench_fib.mem` is the default. `program_wave_demo.mem` is a short demo (18 instructions).

## Reading the Basys 3 display

The display shows 16 bits at a time. `sw[8]` chooses the low or high half. `sw[7:5]` chooses the view.

| Program | Switches | Display |
|---|---|---|
| bench_fib | sw0 | 7ECB |
| bench_fib | sw0 + sw8 | 0619 |
| bench_fib | sw6 | 311A (cycles) |
| bench_fib | sw7 | 2070 (dual-issue cycles) |
| wave_demo | sw0 | 002F (x13) |

LD0 on means the processor has halted (EBREAK). LD7 on means the D-cache has been flushed.

## Notes

- The debug ILA has 5 probes because the BASIC Vivado licence allows at most 5. The processor RTL is not changed by this.
- The LUT count depends on the hardware, not on the program.

## Credits

- Architecture: Gokulan T., Muraleedharan, Varghese, *Euromicro DSD 2020*.
- Python Studio app and JTAG (VIO/ILA) flow: team project, with teammates ADD-NAMES-HERE.
- RTL integration, verification, Vivado flow and reports: Mangalapally Suresh Reddy, IIIT Bangalore.

## License

MIT License (see `LICENSE`). Check the licence terms of the paper's authors and your teammates before you share their parts.
