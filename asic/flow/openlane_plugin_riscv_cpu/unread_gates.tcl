# remove_unread_gates: takes out every gate whose outputs nothing reads, and then the gates only those
# were reading. OpenLane's synthesis puts a buffer behind every second name of a signal
# (SYNTH_DIRECT_WIRE_BUFFERING), read or not: 3.4% of the logic in runs/m9. Registers, latches, clock
# cells, tie cells and SRAMs stay. Nets left without a pin go; nets left with one pin lose their
# route guides, on which detailed routing stops otherwise (DRT-0222).
proc is_supply {net} { expr { [$net getSigType] in {POWER GROUND} } }

proc nets_without_driver {} {
    set n 0
    foreach net [[ord::get_db_block] getNets] {
        if { [is_supply $net] || [llength [$net getBTerms]] || ![llength [$net getITerms]] } { continue }
        set driven 0
        foreach it [$net getITerms] { if { [$it isOutputSignal] } { set driven 1; break } }
        if { !$driven } { incr n }
    }
    return $n
}

proc remove_unread_gates {} {
    set b [ord::get_db_block]
    set undriven [nets_without_driver]
    foreach inst [$b getInsts] {
        set name [$inst getName]
        set outs($name) {}
        set ins($name) {}
        foreach it [$inst getITerms] {
            set net [$it getNet]
            if { $net == "NULL" || [is_supply $net] } { continue }
            set k [$net getName]
            if { ![info exists readers($k)] } { set readers($k) 0 }
            if { [$it isOutputSignal] } { lappend outs($name) $k; set driver($k) $name } else { lappend ins($name) $k; incr readers($k) }
        }
        set master [[$inst getMaster] getName]
        if { [string match *_hd__* $master] && ![regexp {conb|_df|_edf|_dl[xc]|clkbuf|clkinv|diode|tap|fill|decap} $master] && ![string match clkload* $name] } { set can($name) $inst }
    }
    foreach port [$b getBTerms] { incr readers([[$port getNet] getName]) }

    set queue [array names can]
    set area 0.0
    set gone {}
    while { [llength $queue] } {
        set name [lindex $queue end]
        set queue [lrange $queue 0 end-1]
        if { ![info exists can($name)] || ![llength $outs($name)] } { continue }
        set read 0
        foreach k $outs($name) { incr read $readers($k) }
        if { $read } { continue }
        set m [$can($name) getMaster]
        set area [expr { $area + double([$m getWidth]) * [$m getHeight] / 1e12 }]
        lappend gone $can($name)
        unset can($name)
        foreach k $ins($name) {
            if { [incr readers($k) -1] == 0 && [info exists driver($k)] } { lappend queue $driver($k) }
        }
    }
    foreach inst $gone { odb::dbInst_destroy $inst }

    set nets 0
    set cleared 0
    foreach net [$b getNets] {
        if { [is_supply $net] } { continue }
        set pins [expr { [llength [$net getITerms]] + [llength [$net getBTerms]] }]
        if { $pins == 0 } { odb::dbNet_destroy $net; incr nets } elseif { $pins == 1 && [llength [$net getGuides]] } { $net clearGuides; incr cleared }
    }
    puts "\[INFO\] unread gates removed: [llength $gone] ([format %.4f $area]mm2), $nets nets; route guides cleared on $cleared nets with one pin"
    if { [nets_without_driver] > $undriven } { error "remove_unread_gates left gate inputs without a driver" }
}
