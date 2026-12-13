RISC_V_SS_VIVADO_FINAL
======================
Dual-issue RV32IM superscalar processor on Basys 3, with JTAG debug (VIO + ILA).
Source: RISC_V_FPGA_Studio_v4_regression. The processor RTL (src/rtl) is unchanged.
Start-up program in the bitstream: bench_fib (src/memory/program.mem).

FOLDERS
  src/rtl          processor RTL (28 files, unchanged)
  src/fpga         basys3_top (with studio_loader, VIO, ILA), clock_gen, display, buttons
  src/memory       program.mem = bench_fib (the program in the bitstream)
  src/constrs      basys3.xdc (pins, 100 MHz clock)
  src/sim          testbenches: tb_fib (bench_fib), tb_studio_suite (13-program regression),
                   tb_soc (wave_demo; reports FAIL while program.mem holds bench_fib), others
  programs/        assembly sources; program_wave_demo.mem and program_bench_fib.mem
  studio/          Python Studio app (assembler, golden model, JTAG hardware runner)
  vivado/          Vivado project, made by FINAL_BUILD.tcl
  studio_build/    bitstream, debug probes (.ltx) and routed reports, made by FINAL_BUILD.tcl
  final_logs/      progress.txt, simulation logs

ONE-COMMAND FLOW (Vivado Tcl console)
  source D:/FPGA/RISC_V_SS_VIVADO_FINAL/FINAL_BUILD.tcl
    project -> debug IP -> tb_fib sim -> regression sim -> synthesis -> implementation
    -> bitstream -> reports. Stops at the first failed check. Progress: final_logs/progress.txt
  source D:/FPGA/RISC_V_SS_VIVADO_FINAL/PROGRAM_BOARD.tcl
    programs the board over JTAG with basys3_top.bit + basys3_top.ltx

EXPECTED RESULTS
  tb_fib:  x1=0x06197ecb, Cycles=12570, Instructions=20505, IPC=1.631, RESULT: PASS
  tb_studio_suite: STUDIO_SUITE_PASS (13 programs x single and dual issue)
  Board (after programming): sw0 -> 7ECB, sw0+sw8 -> 0619, sw6 -> 311A (cycles),
                             sw6+sw5 -> 5019 (instructions), sw7 -> 2070 (dual-issue cycles)

SWITCH THE START-UP PROGRAM TO wave_demo
  copy programs\program_wave_demo.mem over src\memory\program.mem, set the simulation top
  to tb_soc, and run FINAL_BUILD.tcl again (change "run_sim tb_fib" to "run_sim tb_soc").

STUDIO APP (any program over JTAG, no new bitstream)
  Double-click START_STUDIO.bat (Python 3 with tkinter). It uses studio_build\basys3_top.bit/.ltx.
  It loads the chosen program into block RAM, so the board no longer runs bench_fib afterwards.
