# OpenLane's drt.tcl, followed by post-route antenna repair: diodes on
# the nets that still violate after detailed routing, then an incremental
# detailed_route, until check_antennas is clean (at most
# DRT_ANTENNA_REPAIR_ITERS rounds). The same loop OpenROAD-flow-scripts
# runs after detailed routing. OpenLane's own repair runs only on the
# global routes, so nets whose final metal came out longer than the
# estimate stayed in violation (5 marginal nets on runs/mext_bsel).
source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
read_current_odb

set_thread_count $::env(DRT_THREADS)

set min_layer $::env(RT_MIN_LAYER)
if { [info exists ::env(DRT_MIN_LAYER)] } {
    set min_layer $::env(DRT_MIN_LAYER)
}
set max_layer $::env(RT_MAX_LAYER)
if { [info exists ::env(DRT_MAX_LAYER)] } {
    set max_layer $::env(DRT_MAX_LAYER)
}

proc run_drt { min_layer max_layer } {
    detailed_route\
        -bottom_routing_layer $min_layer\
        -top_routing_layer $max_layer\
        -output_drc $::env(STEP_DIR)/$::env(DESIGN_NAME).drc\
        -droute_end_iter $::env(DRT_OPT_ITERS)\
        -or_seed 42\
        -verbose 1
}

# ECO_SWAP="cell=master ..." in the environment, on an already routed design:
# exchange these cells (e.g. a weaker gate for the last picoseconds of hold) and
# route only their nets again. The new cell must not be wider than the old one.
if { [info exists ::env(ECO_SWAP)] && $::env(ECO_SWAP) != "" } {
    foreach pair $::env(ECO_SWAP) {
        lassign [split $pair "="] name master
        set inst [[ord::get_db_block] findInst $name]
        set new [[ord::get_db] findMaster $master]
        if { $inst == "NULL" || $new == "NULL" } { error "ECO_SWAP: $pair not found" }
        if { [$new getWidth] > [[$inst getMaster] getWidth] } { error "ECO_SWAP: $master is wider" }
        lassign [$inst getLocation] x y
        puts "\[INFO\] ECO: $name [[$inst getMaster] getName] -> $master"
        if { ![$inst swapMaster $new] } { error "ECO_SWAP: $pair failed" }
        $inst setLocation $x $y
        foreach it [$inst getITerms] {
            set net [$it getNet]
            if { $net == "NULL" || [$net isSpecial] } { continue }
            if { [$net getWire] != "NULL" } { odb::dbWire_destroy [$net getWire] }
        }
    }
}

# ROUTED_EDITS=<file>: a list of such changes, also moves and new buffers (routed_edits.tcl)
if { [info exists ::env(ROUTED_EDITS)] && $::env(ROUTED_EDITS) != "" } {
    source $::env(ROUTED_EDITS_SCRIPT)
}

# repair_antennas drops some of the guides that routed_edits.tcl added, in this round or an
# earlier one, and detailed_route then stops (DRT-0218): keep them all and put them back.
proc guide_list {net} {
    set l {}
    foreach g [$net getGuides] { set r [$g getBox]; lappend l [list [[$g getLayer] getName] [$r xMin] [$r yMin] [$r xMax] [$r yMax]] }
    return $l
}
proc save_guides {} {
    array unset ::kept
    foreach net [[ord::get_db_block] getNets] { set l [guide_list $net]; if { [llength $l] } { set ::kept([$net getName]) $l } }
}
proc restore_guides {} {
    set n 0
    set tech [ord::get_db_tech]
    foreach net [[ord::get_db_block] getNets] {
        set name [$net getName]
        if { ![info exists ::kept($name)] } { continue }
        array unset now
        foreach g [guide_list $net] { set now($g) 1 }
        set k 0
        foreach g $::kept($name) {
            if { [info exists now($g)] } { continue }
            set t [$tech findLayer [lindex $g 0]]
            odb::dbGuide_create $net $t $t [odb::Rect r {*}[lrange $g 1 end]]
            incr k
        }
        if { $k } { incr n }
    }
    puts "\[INFO\] guides put back on $n nets"
}

run_drt $min_layer $max_layer

# always kept: antenna repair can stall for an hour, and this is hours of routing
write_db $::env(STEP_DIR)/before_antenna_repair.odb

if { [info exists ::env(SKIP_ANTENNA_REPAIR)] } {
    write_views
    exit
}

set diode_split [split $::env(DIODE_CELL) "/"]
set iter 0
# Every round takes about 0.7GB more memory, so stop when two in a row fix nothing: diodes can't
# help a pin that hangs on long lowest metal itself; it needs a buffer beside it (routed_edits.tcl)
set left [check_antennas]
set stuck 0
while { $left > 0 && $iter < $::env(DRT_ANTENNA_REPAIR_ITERS) && $stuck < 2 } {
    incr iter
    puts "\[INFO\] Post-route antenna repair, round $iter"
    save_guides
    repair_antennas "[lindex $diode_split 0]"
    restore_guides
    run_drt $min_layer $max_layer
    set now_left [check_antennas]
    set stuck [expr { $now_left < $left ? 0 : $stuck + 1 }]
    set left $now_left
}
puts "\[INFO\] Antenna nets after post-route repair: [check_antennas]"

write_views
