# Right before global routing. Timing repair adds thousands of cells wherever there is room; this
# takes out the gates nothing reads and the antenna diodes put in before routing (diodes_under_wires.py
# adds the needed ones afterwards), then lets OpenROAD improve the placement of the rest.
# Registers, latches, SRAMs and the clock tree stay where they are.
source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
read_current_odb
source $::env(UNREAD_GATES_SCRIPT)
set b [ord::get_db_block]

set n 0
foreach inst [$b getInsts] {
    if { [string match *diode* [[$inst getMaster] getName]] && [string match ANTENNA_* [$inst getName]] } { odb::dbInst_destroy $inst; incr n }
}
puts "\[INFO\] antenna diodes from before routing removed: $n"
remove_unread_gates

set held {}
set free {}
foreach inst [$b getInsts] {
    if { [$inst getPlacementStatus] in {FIRM LOCKED COVER} } { continue }
    set clock 0
    foreach it [$inst getITerms] {
        set net [$it getNet]
        if { $net != "NULL" && [$net getSigType] == "CLOCK" } { set clock 1 }
    }
    if { $clock || [string match clk* [$inst getName]] || [regexp {clkbuf|dlclk|tap|fill|decap|_df|_edf|_dlx} [[$inst getMaster] getName]] } {
        $inst setPlacementStatus FIRM
        lappend held $inst
    } else {
        lappend free $inst
    }
}
proc wire_mm {} {
    set sum 0
    foreach net [[ord::get_db_block] getNets] {
        if { [is_supply $net] } { continue }
        set r [$net getTermBBox]
        set sum [expr { $sum + [$r dx] + [$r dy] }]
    }
    return [format %.1f [expr { $sum / 1e6 }]]
}
puts "\[INFO\] cells free to move: [llength $free], held: [llength $held]; half-perimeter wire [wire_mm]mm"
improve_placement
foreach inst $held { $inst setPlacementStatus PLACED }
check_placement -verbose
puts "\[INFO\] half-perimeter wire afterwards [wire_mm]mm"
write_views
