# =============================================================================
#  RISC_V_SS_VIVADO_FINAL : complete Vivado flow in one command
#  Dual-issue RV32IM processor + JTAG debug (VIO + ILA) on Basys 3 (xc7a35tcpg236-1)
#
#  Run in the Vivado Tcl console:
#      source D:/FPGA/RISC_V_SS_VIVADO_FINAL/FINAL_BUILD.tcl
#
#  Steps (progress is written to final_logs/progress.txt):
#    1. Create a new project in vivado/ from the sources in src/
#    2. Create the JTAG debug IP (riscv_vio, riscv_ila) from the Vivado catalog
#    3. Simulation 1 : tb_fib          (bench_fib start-up program, must print RESULT: PASS)
#    4. Simulation 2 : tb_studio_suite (13 programs x single/dual issue, must print STUDIO_SUITE_PASS)
#    5. Synthesis, implementation, bitstream
#    6. Reports + basys3_top.bit + basys3_top.ltx into studio_build/
#  The processor RTL in src/rtl is used unchanged. A failed check stops the flow.
# =============================================================================
set root [file normalize [file dirname [info script]]]
set src  $root/src
set logdir $root/final_logs
set out  $root/studio_build
file mkdir $logdir
file mkdir $out
set ::plog $logdir/progress.txt
set fh [open $::plog w]; close $fh

proc step {msg} {
    set fh [open $::plog a]
    puts $fh "[clock format [clock seconds] -format {%H:%M:%S}]  $msg"
    close $fh
    puts "FINAL: $msg"
}
proc fail {msg} { step "FAILED: $msg"; error $msg }

step "Flow started in $root"

# ----------------------------------------------------------------- 1. project
if {[current_project -quiet] ne ""} { close_project }
create_project -force riscv_ss_final $root/vivado -part xc7a35tcpg236-1
set_property target_language Verilog [current_project]

add_files -norecurse [glob $src/rtl/*.v $src/fpga/*.v]
add_files -norecurse [list $src/rtl/rv32_defs.vh $src/memory/program.mem]
set_property file_type {Verilog Header}             [get_files rv32_defs.vh]
set_property file_type {Memory Initialization Files} [get_files program.mem]
add_files -fileset constrs_1 -norecurse $src/constrs/basys3.xdc
add_files -fileset sim_1 -norecurse [glob $src/sim/*.v]
add_files -fileset sim_1 -norecurse [list $src/sim/zero.mem $src/sim/studio_suite.mem]
set_property file_type {Memory Initialization Files} [get_files [list $src/sim/zero.mem $src/sim/studio_suite.mem]]
set_property include_dirs [list $src/rtl] [get_filesets sources_1]
set_property include_dirs [list $src/rtl] [get_filesets sim_1]
set_property top basys3_top [get_filesets sources_1]
set_property top tb_fib     [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
step "Project created: $root/vivado/riscv_ss_final.xpr"

# ----------------------------------------------------------------- 2. JTAG debug IP
foreach {ip kind} {riscv_vio vio riscv_ila ila} {
    if {[llength [get_ips -quiet $ip]] == 0} {
        create_ip -name $kind -vendor xilinx.com -library ip -module_name $ip
    }
}
set_property -dict [list \
    CONFIG.C_NUM_PROBE_IN {23}  CONFIG.C_NUM_PROBE_OUT {11} \
    CONFIG.C_PROBE_IN0_WIDTH {32}  CONFIG.C_PROBE_IN1_WIDTH {32}  CONFIG.C_PROBE_IN2_WIDTH {1} \
    CONFIG.C_PROBE_IN3_WIDTH {1}   CONFIG.C_PROBE_IN4_WIDTH {32}  CONFIG.C_PROBE_IN5_WIDTH {32} \
    CONFIG.C_PROBE_IN6_WIDTH {32}  CONFIG.C_PROBE_IN7_WIDTH {32}  CONFIG.C_PROBE_IN8_WIDTH {32} \
    CONFIG.C_PROBE_IN9_WIDTH {32}  CONFIG.C_PROBE_IN10_WIDTH {32} CONFIG.C_PROBE_IN11_WIDTH {32} \
    CONFIG.C_PROBE_IN12_WIDTH {32} CONFIG.C_PROBE_IN13_WIDTH {32} CONFIG.C_PROBE_IN14_WIDTH {1} \
    CONFIG.C_PROBE_IN15_WIDTH {1}  CONFIG.C_PROBE_IN16_WIDTH {1}  CONFIG.C_PROBE_IN17_WIDTH {1} \
    CONFIG.C_PROBE_IN18_WIDTH {32} CONFIG.C_PROBE_IN19_WIDTH {32} CONFIG.C_PROBE_IN20_WIDTH {32} \
    CONFIG.C_PROBE_IN21_WIDTH {32} CONFIG.C_PROBE_IN22_WIDTH {1} \
    CONFIG.C_PROBE_OUT0_WIDTH {1}  CONFIG.C_PROBE_OUT1_WIDTH {1}  CONFIG.C_PROBE_OUT2_WIDTH {1} \
    CONFIG.C_PROBE_OUT3_WIDTH {1}  CONFIG.C_PROBE_OUT4_WIDTH {5}  CONFIG.C_PROBE_OUT5_WIDTH {1} \
    CONFIG.C_PROBE_OUT6_WIDTH {1}  CONFIG.C_PROBE_OUT7_WIDTH {1}  CONFIG.C_PROBE_OUT8_WIDTH {14} \
    CONFIG.C_PROBE_OUT9_WIDTH {32} CONFIG.C_PROBE_OUT10_WIDTH {1} \
] [get_ips riscv_vio]
for {set i 0} {$i < 11} {incr i} {
    set key CONFIG.C_PROBE_OUT${i}_INIT_VAL
    if {[lsearch -exact [list_property [get_ips riscv_vio]] $key] >= 0} {
        set_property $key {0x0} [get_ips riscv_vio]
    }
}
# BASIC licence: at most 5 ILA probes (rst, dbg_stage, dbg_ret_a, dbg_ret_b, halted)
set_property -dict [list \
    CONFIG.C_NUM_OF_PROBES {5} CONFIG.C_DATA_DEPTH {1024} CONFIG.C_INPUT_PIPE_STAGES {1} CONFIG.C_ADV_TRIGGER {false} \
    CONFIG.C_PROBE0_WIDTH {1} CONFIG.C_PROBE1_WIDTH {264} CONFIG.C_PROBE2_WIDTH {1} \
    CONFIG.C_PROBE3_WIDTH {1} CONFIG.C_PROBE4_WIDTH {1} \
] [get_ips riscv_ila]
generate_target all [get_ips {riscv_vio riscv_ila}]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
step "JTAG debug IP ready: riscv_vio (23 in / 11 out), riscv_ila (5 probes, 1024 samples)"

# ----------------------------------------------------------------- 3 + 4. simulations
proc run_sim {top passtext name} {
    global src logdir
    set ss [get_filesets sim_1]
    set_property top $top $ss
    update_compile_order -fileset sim_1
    set simdir [file join [get_property DIRECTORY [current_project]] riscv_ss_final.sim sim_1 behav xsim]
    file mkdir $simdir
    # stage the $readmemh files next to the simulator (fallback for XSim)
    file copy -force $src/memory/program.mem $simdir/program.mem
    file copy -force $src/sim/zero.mem         $simdir/zero.mem
    file copy -force $src/sim/studio_suite.mem $simdir/studio_suite.mem
    foreach f {simulate.log xsim.log} { file delete -force [file join $simdir $f] }
    step "Simulation started: $top"
    launch_simulation -simset sim_1 -mode behavioral
    catch {close_sim -force}
    set text ""
    foreach f {simulate.log xsim.log} {
        set p [file join $simdir $f]
        if {[file exists $p]} { set h [open $p r]; append text [read $h]; close $h }
    }
    set h [open [file join $logdir $name.log] w]; puts $h $text; close $h
    if {[string first $passtext $text] < 0 || [regexp {RESULT: FAIL|ASSERT-FAIL|Fatal:} $text]} {
        fail "$top did not pass. See final_logs/$name.log"
    }
    foreach line [split $text "\n"] {
        if {[regexp {Cycles=|Instructions=|x1=|Memory\[|STUDIO_SUITE_PASS|RESULT:} $line]} { step "   $line" }
    }
    step "Simulation PASSED: $top"
}
run_sim tb_fib          {RESULT: PASS}       sim_tb_fib
run_sim tb_studio_suite {STUDIO_SUITE_PASS:} sim_regression_suite
set_property top tb_fib [get_filesets sim_1]

# ----------------------------------------------------------------- 5. synthesis + implementation + bitstream
foreach f {basys3_top.bit basys3_top.ltx} { file delete -force [file join $out $f] }
step "Synthesis started (debug IP is synthesised first)"
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { fail "Synthesis did not finish. See vivado/riscv_ss_final.runs/synth_1/runme.log" }
step "Synthesis finished"
step "Implementation + bitstream started"
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { fail "Implementation/bitstream did not finish. See vivado/riscv_ss_final.runs/impl_1/runme.log" }
step "Implementation + bitstream finished"

# ----------------------------------------------------------------- 6. reports + files
open_run impl_1
report_timing_summary -delay_type min_max -report_unconstrained -file $out/timing.txt
report_timing -delay_type max -max_paths 10 -file $out/critical_paths.txt
report_utilization -file $out/utilization.txt
report_utilization -hierarchical -file $out/hierarchy.txt
report_drc   -file $out/drc.txt
report_power -file $out/power.txt
report_route_status -file $out/route_status.txt
set bit [file join [get_property DIRECTORY [get_runs impl_1]] basys3_top.bit]
if {![file exists $bit]} { fail "No bitstream was written" }
file copy -force $bit $out/basys3_top.bit
write_debug_probes -force $out/basys3_top.ltx

set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set whs [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
set luts 0; set ffs 0
regexp {\| Slice LUTs\s+\|\s+(\d+)} [read [set h [open $out/utilization.txt r]]] -> luts; close $h
regexp {\| Slice Registers\s+\|\s+(\d+)} [read [set h [open $out/utilization.txt r]]] -> ffs; close $h
step "Timing: WNS = $wns ns, WHS = $whs ns (both must be >= 0)"
step "Utilization: $luts LUTs, $ffs flip-flops"
if {$wns < 0 || $whs < 0} { step "WARNING: timing not met. Do not program the board." }
step "DONE. Bitstream: $out/basys3_top.bit  Probes: $out/basys3_top.ltx"
step "Next: source $root/PROGRAM_BOARD.tcl"
