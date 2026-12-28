# Shared by layout_edits.tcl and routed_edits.tcl. Names without backslashes.
set edit_prefix edit ;# names of new cells and nets
proc edit_find {name} {
    if { ![info exists ::edit_insts] } {
        foreach i [[ord::get_db_block] getInsts] { set ::edit_insts([string map {\\ ""} [$i getName]]) $i }
    }
    if { ![info exists ::edit_insts($name)] } { error "LAYOUT_EDITS: no cell $name" }
    return $::edit_insts($name)
}
proc edit_term {inst names} {
    foreach n $names { set t [$inst findITerm $n]; if { $t != "NULL" } { return $t } }
    error "LAYOUT_EDITS: [$inst getName] has none of the pins $names"
}
proc edit_master {name} {
    set m [[ord::get_db] findMaster sky130_fd_sc_hd__$name]
    if { $m == "NULL" } { error "LAYOUT_EDITS: no cell type $name" }
    return $m
}
proc edit_clock {reg buf} {
    set t [edit_term [edit_find $reg] CLK]
    set to [edit_find $buf]
    # climb from the register: only through buffers, never past a clock gate
    set inst [edit_find $reg]
    set ok 0
    while { !$ok } {
        set d [[[edit_term $inst {CLK A}] getNet] getFirstOutput]
        if { $d == "NULL" } { break }
        set inst [$d getInst]
        if { ![regexp {__(clk)?buf_|__clkdlybuf} [[$inst getMaster] getName]] } { break }
        if { [$inst getName] == [$to getName] } { set ok 1 }
    }
    if { !$ok } { error "LAYOUT_EDITS: $buf doesn't drive $reg through buffers alone" }
    lassign [[edit_find $reg] getLocation] x y
    lassign [$to getLocation] bx by
    odb::dbITerm_disconnect $t
    odb::dbITerm_connect $t [[edit_term $to X] getNet]
    puts "\[INFO\] EDIT: clock of $reg from $buf, [expr {(abs($x-$bx)+abs($y-$by))/1000}]um away"
}
proc edit_buffer {pin master} {
    set k [string last / $pin]
    set inst [edit_find [string range $pin 0 $k-1]]
    set out [edit_term $inst [string range $pin $k+1 end]]
    set net [$out getNet]
    set block [ord::get_db_block]
    set n [incr ::edit_count]
    set new [odb::dbNet_create $block ${::edit_prefix}_net$n]
    foreach t [$net getITerms] { if { [$t getInst] != $inst } { odb::dbITerm_disconnect $t; odb::dbITerm_connect $t $new } }
    if { [llength [$net getBTerms]] } { error "LAYOUT_EDITS: $pin drives a port" }
    set b [odb::dbInst_create $block [edit_master $master] ${::edit_prefix}_buf$n]
    $b setOrient [$inst getOrient]
    $b setLocation {*}[$inst getLocation]
    $b setPlacementStatus PLACED
    odb::dbITerm_connect [edit_term $b A] $net
    odb::dbITerm_connect [edit_term $b X] $new
    puts "\[INFO\] EDIT: buffer $master after $pin, [expr {[llength [$new getITerms]]-1}] loads"
    return $b
}
proc edit_swap {name master} {
    set i [edit_find $name]
    if { ![$i swapMaster [edit_master $master]] } { error "LAYOUT_EDITS: swap $name $master failed" }
    puts "\[INFO\] EDIT: $name is now $master"
}
