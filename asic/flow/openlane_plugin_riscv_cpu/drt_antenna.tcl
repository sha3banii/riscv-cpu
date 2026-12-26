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

run_drt $min_layer $max_layer

set diode_split [split $::env(DIODE_CELL) "/"]
set iter 0
while { [check_antennas] > 0 && $iter < $::env(DRT_ANTENNA_REPAIR_ITERS) } {
    incr iter
    puts "\[INFO\] Post-route antenna repair, round $iter"
    repair_antennas "[lindex $diode_split 0]"
    run_drt $min_layer $max_layer
}
puts "\[INFO\] Antenna nets after post-route repair: [check_antennas]"

write_views
