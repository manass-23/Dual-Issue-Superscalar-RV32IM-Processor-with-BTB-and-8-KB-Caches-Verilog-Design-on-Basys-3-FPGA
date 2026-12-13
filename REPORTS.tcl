# Write every implementation report of the FINAL build into reports/
#     source D:/FPGA/RISC_V_SS_VIVADO_FINAL/REPORTS.tcl
set root [file normalize [file dirname [info script]]]
set out  $root/reports
file mkdir $out
if {[current_project -quiet] eq ""} { open_project $root/vivado/riscv_ss_final.xpr }
open_run impl_1
report_timing_summary -delay_type min_max -max_paths 10 -file $out/timing_summary.txt
report_timing -delay_type max -max_paths 10 -file $out/critical_paths.txt
report_utilization                -file $out/utilization.txt
report_utilization -hierarchical  -file $out/utilization_hierarchy.txt
report_power                      -file $out/power.txt
report_drc                        -file $out/drc.txt
report_methodology                -file $out/methodology.txt
report_route_status               -file $out/route_status.txt
report_clock_utilization          -file $out/clock_utilization.txt
report_io                         -file $out/io.txt
puts "Reports written to $out"
