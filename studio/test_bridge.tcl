# Isolated Tcl bridge mock: not a simulation of Vivado, JTAG, or the processor.
set f [open [file join [file dirname [info script]] hardware.tcl]]; set code [read $f]; close $f
set cut [string last {if {[catch {main} msg options]} } $code]
if {$cut < 0} {error "main entry not found"}
eval [string range $code 0 [expr {$cut-1}]]
set vio mock
array set widths {vio_enable 1 vio_reset 1 vio_step_mode 1 vio_step 1 vio_reg_addr 5 vio_single_issue 1 vio_load_req 1 vio_load_write 1 vio_load_addr 14 vio_load_data 32 vio_load_read 1}
foreach name [array names widths] {set outs($name) $name; set actual($name) 0; set staged($name) 0}
foreach name {loader_ack loader_busy loader_allowed loader_rdata rst halted single_active} {set ins($name) $name;set values($name) 0}
set inject 0
proc get_property {prop obj} {
    global widths staged values
    switch $prop {
        PROBE_PORT_BIT_COUNT {return $widths($obj)}
        OUTPUT_VALUE {return [format %x $staged($obj)]}
        INPUT_VALUE {return [format %x $values($obj)]}
        default {error "Mock unsupported property $prop"}
    }
}
proc set_property {prop val obj} {
    global widths staged
    if {$prop ne "OUTPUT_VALUE"} {error "Mock unsupported property $prop"}
    if {[string length $val] != ($widths($obj)+3)/4} {error "Wrong hex width"}
    set staged($obj) [hexnum $val]
}
proc refresh_hw_vio {args} {
    global actual staged
    if {[lsearch -exact $args -update_output_values]>=0} {array set staged [array get actual]}
}
proc commit_hw_vio {args} {
    global actual staged values ram inject
    array set actual [array get staged]
    if {$inject} {set actual(vio_enable) 0}
    set values(rst) $actual(vio_reset)
    set values(loader_allowed) [expr {$actual(vio_enable)&&$actual(vio_reset)}]
    if {$values(loader_allowed) && $actual(vio_load_req)!=$values(loader_ack)} {
        set addr $actual(vio_load_addr)
        if {$actual(vio_load_write)} {set ram($addr) $actual(vio_load_data)} elseif {$actual(vio_load_read)} {set values(loader_rdata) [expr {[info exists ram($addr)]?$ram($addr):0}]} else {array unset ram}
        set values(loader_ack) $actual(vio_load_req)
    }
}
set request 0
setv vio_enable 1 vio_reset 1 vio_reg_addr 31
loadcmd clear 0 0
checkword 0 0
loadcmd write 2 0xFEDCBA98
checkword 2 0xFEDCBA98
if {![catch {checkword 2 0} msg] || ![string match {*BRAM readback mismatch*} $msg]} {error "Readback checker failed"}
set inject 1
if {![catch {setv vio_reg_addr 5} msg] || ![string match {*vio_enable expected=1 actual=0*} $msg]} {error "Unrelated bit corruption not detected"}
puts "BRIDGE MOCK PASS: full vector, fixed hex widths, toggle commands, readback, corruption detection. No hardware tested."
