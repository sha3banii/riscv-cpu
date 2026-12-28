# Small edits to a placed design, from the file LAYOUT_EDITS; sourced by
# timing_postgrt.tcl before its routing estimate and legalisation. One per line:
#   clock <register> <buffer>   move the register's clock pin to this clock buffer's
#                               output, further up its own branch (earlier clock)
#   buffer <cell>/<pin> <master> new buffer next to an output, driving all its loads
#   swap <cell> <master>        another cell of the same function
# Names as in the netlist, without backslashes.
source [file join [file dirname $::env(LAYOUT_EDITS_SCRIPT)] layout_edits_lib.tcl]
set edit_f [open $::env(LAYOUT_EDITS)]
foreach edit_l [split [read $edit_f] "\n"] {
    set edit_l [string trim [regsub {#.*} $edit_l ""]]
    if { $edit_l != "" } { lassign [split $edit_l] what a b; edit_$what $a $b }
}
close $edit_f
