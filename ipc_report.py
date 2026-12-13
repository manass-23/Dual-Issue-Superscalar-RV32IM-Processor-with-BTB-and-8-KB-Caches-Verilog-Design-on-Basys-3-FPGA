"""Print an IPC table from the Vivado simulation logs in final_logs/."""
import re
from pathlib import Path

LOGS = Path(r"D:\FPGA\RISC_V_SS_VIVADO_FINAL\final_logs")
NAMES = ["t01_alu", "t02_forward", "t03_loaduse", "t04_memory", "t05_branch", "t06_jump",
         "t07_muldiv", "t08_halt", "t09_pairs", "t10_system", "wave_demo",
         "bench_independent", "bench_dependent"]

rows = {}
for m in re.finditer(r"CASE (\d+) single=(\d) cycles=(\d+) retired=(\d+) dual=(\d+)",
                     (LOGS / "sim_regression_suite.log").read_text()):
    case, single, cycles, retired, dual = map(int, m.groups())
    rows.setdefault(case, {})["single" if single else "dual"] = (cycles, retired, dual)

print(f"{'program':18} {'instr':>6} {'cyc dual':>8} {'IPC dual':>8} {'cyc single':>10} {'IPC single':>10} {'speed-up':>8}")
for case in sorted(rows):
    cd, n, _ = rows[case]["dual"]
    cs, _, _ = rows[case]["single"]
    print(f"{NAMES[case-1]:18} {n:6} {cd:8} {n/cd:8.3f} {cs:10} {n/cs:10.3f} {cs/cd:7.2f}x")

fib = (LOGS / "sim_tb_fib.log").read_text()
c, n = map(int, re.search(r"Cycles=(\d+) Instructions=(\d+)", fib).groups())
print(f"{'bench_fib':18} {n:6} {c:8} {n/c:8.3f}  (dual issue, from tb_fib)")
