# Program the Basys 3 over JTAG with the FINAL build (bitstream + debug probes).
# Board: connected by USB, power ON, JP1 = JTAG, all switches down.
#     source D:/FPGA/RISC_V_SS_VIVADO_FINAL/PROGRAM_BOARD.tcl
set root [file normalize [file dirname [info script]]]
set bit $root/studio_build/basys3_top.bit
set ltx $root/studio_build/basys3_top.ltx
foreach f [list $bit $ltx] { if {![file exists $f]} { error "Missing $f. Run FINAL_BUILD.tcl first." } }
open_hw_manager
connect_hw_server -allow_non_jtag
open_hw_target
set dev [lindex [get_hw_devices xc7a35t*] 0]
if {$dev eq ""} { error "No xc7a35t found. Check the USB cable, power switch and JP1 jumper." }
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
set_property PROGRAM.FILE $bit $dev
set_property PROBES.FILE  $ltx $dev
set_property FULL_PROBES.FILE $ltx $dev
program_hw_devices $dev
refresh_hw_device $dev
puts "BOARD PROGRAMMED. bench_fib runs at once: LD0 + LD7 on, decimal points on."
puts "sw0 up -> 7ECB, sw0+sw8 up -> 0619 (x1 = 0x06197ECB = Fibonacci 40)."
puts "VIO and ILA are visible in the Hardware Manager (hw_vio_1, hw_ila_1)."
