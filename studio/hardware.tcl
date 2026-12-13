# Studio hardware bridge v4: verified full-vector commits, loader gate and BRAM readback.
proc one {xs description} {
    if {[llength $xs] != 1} {error "Expected one $description; found [llength $xs]: $xs"}
    return [lindex $xs 0]
}
proc probe {core type idx name} {
    set matches {}
    foreach p [get_hw_probes -of_objects $core] {
        if {[get_property TYPE $p] ne $type} {continue}
        set n [get_property NAME $p]
        regsub {\[[0-9]+(:[0-9]+)?\]$} $n {} n
        if {[lindex [split $n /] end] eq $name} {lappend matches $p}
    }
    if {[llength $matches] == 1} {return [lindex $matches 0]}
    # The generated LTX can name a signal after its hierarchical net.
    set matches {}
    foreach p [get_hw_probes -of_objects $core] {
        if {[get_property TYPE $p] ne $type} {continue}
        if {![catch {get_property PROBE_PORT $p} v] && $v eq $idx} {lappend matches $p}
    }
    return [one $matches "$type probe $idx ($name)"]
}
proc hexnum {v} {
    set v [string trim $v]
    if {![regexp {^(0[xX])?([0-9a-fA-F]+)$} $v -> prefix digits]} {
        error "Invalid VIO hex value: $v"
    }
    # Parse as a positive integer without scan %x signed conversion.
    # Keep excess bits so the caller can reject out-of-range values.
    return [expr "0x$digits + 0"]
}
proc setv {args} {
    global vio outs desired

    if {[llength $args] % 2 != 0} {error "Invalid VIO arguments"}
    if {![array exists desired]} {
        refresh_hw_vio -update_output_values $vio
        foreach name [array names outs] {
            set desired($name) [hexnum [get_property OUTPUT_VALUE $outs($name)]]
        }
    }
    foreach {name value} $args {
        if {![info exists outs($name)]} {error "Unknown VIO output: $name"}
        set width [get_property PROBE_PORT_BIT_COUNT $outs($name)]
        if {$value < 0 || $value >= (1 << $width)} {
            error "Value outside probe width: $name=$value"
        }
        set desired($name) $value
    }
    # Stage the entire desired vector, including unchanged control bits.
    foreach name [lsort [array names outs]] {
        set p $outs($name)
        set width [get_property PROBE_PORT_BIT_COUNT $p]
        set digits [expr {($width + 3) / 4}]
        set_property OUTPUT_VALUE [format "%0${digits}X" $desired($name)] $p
    }
    commit_hw_vio $vio
    # Read back the full vector immediately. Retain the settling interval
    # and check again if the first hardware refresh has not caught up.
    foreach delay {0 10} {
        if {$delay} {after $delay}
        refresh_hw_vio -update_output_values $vio
        set mismatches {}
        foreach name [lsort [array names outs]] {
            set actual [hexnum [get_property OUTPUT_VALUE $outs($name)]]
            if {$actual != $desired($name)} {
                lappend mismatches "$name expected=$desired($name) actual=$actual"
            }
        }
        if {![llength $mismatches]} {return}
    }
    error "VIO full-vector readback mismatch: [join $mismatches {; }]"
}
proc loader_status {label} {
    global vio outs
    refresh_hw_vio -update_output_values $vio
    set fields {}
    foreach n {vio_enable vio_reset vio_load_req vio_load_write vio_load_addr vio_load_read} {
        lappend fields "$n=[get_property OUTPUT_VALUE $outs($n)]"
    }
    foreach n {rst single_active loader_ack loader_busy loader_allowed halted} {
        lappend fields "$n=[readv $n]"
    }
    puts "STUDIO DIAG: $label: [join $fields { }]"
    flush stdout
}
proc sample {} {global vio; refresh_hw_vio $vio}
proc readv {name} {
    global ins
    set v [string trim [get_property INPUT_VALUE $ins($name)]]
    if {[catch {hexnum $v} value]} {error "Invalid hardware read $name = $v"}
    return $value
}
proc waitval {name value timeout_ms} {
    set end [expr {[clock milliseconds]+$timeout_ms}]
    while {[clock milliseconds] < $end} {
        sample
        if {[readv $name] == $value} {return}
        after 5
    }
    catch {loader_status "timeout $name expected=$value"}
    error "Timeout waiting for $name=$value; last read=[readv $name]. See STUDIO DIAG above."
}
proc loadcmd {op addr data} {
    global request
    waitval loader_allowed 1 3000
    waitval loader_busy 0 3000
    waitval loader_ack $request 3000
    set next [expr {1-$request}]
    setv vio_load_write [expr {$op eq "write"}] vio_load_read [expr {$op eq "read"}] vio_load_addr $addr vio_load_data $data
    setv vio_load_req $next
    waitval loader_ack $next 3000
    waitval loader_busy 0 3000
    waitval loader_allowed 1 3000
    set request $next
    if {$op eq "read"} {sample; return [readv loader_rdata]}
}
proc checkword {addr expected} {
    set actual [loadcmd read $addr 0]
    if {$actual != $expected} {error [format "BRAM readback mismatch at word %04X: expected %08X actual %08X" $addr $expected $actual]}
}
proc run_one {job mode} {
    global request ila ins outs
    puts "STUDIO: Preparing $mode run"
    # Enter host reset and wait for the actual reset signal.
    sample
    set request [readv loader_ack]
    # Align toggle before enabling access; no stale transaction can start.
    setv vio_enable 1 vio_reset 1 vio_step_mode 0 vio_step 0 vio_single_issue [expr {$mode eq "single"}] vio_load_req $request vio_load_write 0 vio_load_read 0
    waitval rst 1 3000
    waitval single_active [expr {$mode eq "single"}] 3000
    sample
    set request [readv loader_ack]
    setv vio_load_req $request
    loader_status "before clear"
    loadcmd clear 0 0
    # Check both edges and the data base of the cleared BRAM.
    foreach addr {0 2048 16383} {checkword $addr 0}
    waitval loader_busy 0 3000
    set fh [open [file join $job words.txt] r]
    set count 0
    while {[gets $fh line]>=0} {
        if {![regexp {^([0-9a-fA-F]+) ([0-9a-fA-F]+)$} $line -> a d]} {close $fh; error "Invalid loader word: $line"}
        set addr [hexnum $a]
        set data [hexnum $d]
        if {$addr<0 || $addr>=16384} {close $fh; error "Address outside BRAM"}
        if {[catch {loadcmd write $addr $data; checkword $addr $data} msg]} {close $fh; error "BRAM word write failed at word address $addr: $msg"}
        incr count
    }
    close $fh
    puts "STUDIO: Loaded and read back $count nonzero words; BRAM clear acknowledged and spot-checked."
    # Arm before release. Reset is held at 1; trigger at first sample of rst=0.
    set trace_ok 1
    if {[catch {
    catch {stop_hw_ila $ila}
    set_property CONTROL.DATA_DEPTH 1024 $ila
    set_property CONTROL.TRIGGER_POSITION 0 $ila
    # Trigger mode and capture mode are fixed by this ILA configuration.
    set_property CONTROL.TRIGGER_CONDITION AND $ila
    foreach ip [get_hw_probes -of_objects $ila] {
        set w [get_property PROBE_PORT_BIT_COUNT $ip]
        set_property TRIGGER_COMPARE_VALUE "eq${w}'b[string repeat X $w]" $ip
    }
    set_property TRIGGER_COMPARE_VALUE {eq1'b0} [probe $ila ila 0 rst]
    run_hw_ila $ila
    } err]} {set trace_ok 0; puts "STUDIO: ILA arm failed: $err"}
    setv vio_reset 0
    waitval rst 0 3000
    # hardware executes at 25 MHz, polling latency is NOT processor execution time
    waitval halted 1 10000
    waitval mem_flushed 1 10000
    sample
    set tmp [file join $job ${mode}.tmp]
    set out [open $tmp w]
    foreach n {perf_cycles perf_instret perf_dual perf_ldstall perf_branch perf_mispred perf_icmiss perf_dcmiss perf_membusy perf_exbusy perf_issue perf_bubble perf_dcwb dbg_pc halted mem_flushed single_active} {
        puts $out "$n [readv $n]"
    }
    for {set i 0} {$i<32} {incr i} {
        setv vio_reg_addr $i
        after 2
        sample
        puts $out "x$i [readv dbg_reg_data]"
    }
    close $out
    file rename -force $tmp [file join $job ${mode}.txt]
    # Trace export is separate from register verification. Keep results if capture fails.
    if {$trace_ok && [catch {
        wait_on_hw_ila -timeout 1 $ila
        set captured [upload_hw_ila_data $ila]
        write_hw_ila_data -force -csv_file [file join $job ${mode}.csv] $captured
    } err]} {puts "STUDIO: ILA export failed: $err"}
    # After capturing architectural registers and trace, reset the core and
    # read back final data words directly from flushed main memory.
    setv vio_reset 1
    waitval loader_allowed 1 3000
    set fh [open [file join $job memory_check.txt] r]
    set out [open [file join $job ${mode}_memory.tmp] w]
    while {[gets $fh line]>=0} {
        if {![regexp {^[0-9a-fA-F]+$} $line]} {error "Invalid memory check address"}
        set addr [hexnum $line]
        puts $out [format "%04x %08x" $addr [loadcmd read $addr 0]]
    }
    close $fh; close $out
    file rename -force [file join $job ${mode}_memory.tmp] [file join $job ${mode}_memory.txt]
    puts "STUDIO: $mode complete (registers, counters and memory readback)"

}
proc main {} {
    global argv vio ila outs ins request
    if {[llength $argv]!=5} {error "Usage: bit ltx job mode program_flag"}
    lassign $argv bit ltx job mode program_flag
    if {$mode ni {dual single compare suite}} {error "Unknown mode"}
    open_hw_manager
    connect_hw_server
    set target [one [get_hw_targets */xilinx_tcf/Digilent/*] {Digilent JTAG target}]
    current_hw_target $target
    puts "STUDIO: Original JTAG frequency = [get_property PARAM.FREQUENCY $target] Hz"
    # Choose a supported low JTAG rate; never fall back to the default 15 MHz.
    set chosen 0
    foreach hz {6000000 3000000 1500000 1000000 250000} {
        if {![catch {set_property PARAM.FREQUENCY $hz $target}] && [get_property PARAM.FREQUENCY $target] <= 6000000} {set chosen 1; break}
    }
    if {!$chosen} {error "Cannot select a supported JTAG frequency <= 6 MHz"}
    puts "STUDIO: Selected JTAG frequency = [get_property PARAM.FREQUENCY $target] Hz"
    open_hw_target
    set dev [one [get_hw_devices -filter {NAME =~ *xc7a35t*}] {Basys 3 device}]
    current_hw_device $dev
    set_property PROGRAM.FILE $bit $dev
    set_property PROBES.FILE $ltx $dev
    if {$program_flag} {program_hw_devices $dev}
    refresh_hw_device $dev
    set vio [one [get_hw_vios -of_objects $dev] VIO]
    if {[llength [get_hw_probes -of_objects $vio -filter {TYPE == vio_output}]] != 11 || [llength [get_hw_probes -of_objects $vio -filter {TYPE == vio_input}]] != 23} {error "Wrong bitstream/probes: Studio v4 requires 11 VIO outputs and 23 inputs. Run BUILD_ONCE.bat."}
    set ila [one [get_hw_ilas -of_objects $dev] ILA]
    set i 0
    foreach n {vio_enable vio_reset vio_step_mode vio_step vio_reg_addr vio_single_issue vio_load_req vio_load_write vio_load_addr vio_load_data vio_load_read} {
        set outs($n) [probe $vio vio_output $i $n]
        set_property OUTPUT_VALUE_RADIX HEX $outs($n)
        puts "STUDIO MAP: OUT $i $n -> $outs($n) ([get_property PROBE_PORT_BIT_COUNT $outs($n)] bits)"
        incr i
    }
    set i 0
    foreach n {dbg_reg_data dbg_pc halted mem_flushed perf_cycles perf_instret perf_dual perf_ldstall perf_branch perf_mispred perf_icmiss perf_dcmiss perf_membusy perf_exbusy loader_ack loader_busy rst single_active perf_issue perf_bubble perf_dcwb loader_rdata loader_allowed} {
        set ins($n) [probe $vio vio_input $i $n]
        set_property INPUT_VALUE_RADIX HEX $ins($n)
        puts "STUDIO MAP: IN $i $n -> $ins($n) ([get_property PROBE_PORT_BIT_COUNT $ins($n)] bits)"
        incr i
    }
    # Synchronize all output settings before doing transactions.
    refresh_hw_vio -update_output_values $vio
    sample
    set request [readv loader_ack]
    setv vio_enable 1 vio_reset 0 vio_step_mode 1 vio_step 0 vio_reg_addr 0 vio_single_issue 0 vio_load_req $request vio_load_write 0 vio_load_addr 0 vio_load_data 0 vio_load_read 0
    after 20
    loader_status "initial controls"
    waitval rst 0 3000
    if {$mode eq "suite"} {
        set f [open [file join $job suite.txt] r]
        set names [split [string trim [read $f]] "\n"]; close $f
        foreach name $names {
            if {![regexp {^[a-zA-Z0-9_]+$} $name]} {error "Invalid suite job name"}
            puts "STUDIO TEST: $name"; flush stdout
            run_one [file join $job $name] dual
            run_one [file join $job $name] single
        }
    } elseif {$mode eq "compare"} {run_one $job dual; run_one $job single} else {run_one $job $mode}
    # Core is left in reset after memory readback. Close target cleanly.
    close_hw_target
    close_hw_manager
    puts "STUDIO: SUCCESS"
}
if {[catch {main} msg options]} {
    puts stderr "STUDIO ERROR: $msg"
    if {[dict exists $options -errorinfo]} {puts stderr [dict get $options -errorinfo]}
    flush stderr
    catch {setv vio_enable 1 vio_reset 1 vio_step_mode 1 vio_step 0}
    catch {close_hw_target}
    exit 1
}
