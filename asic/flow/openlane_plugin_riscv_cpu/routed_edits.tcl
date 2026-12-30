# Small edits to an already routed design, from the file ROUTED_EDITS; sourced by
# drt_antenna.tcl, which then routes only the nets touched here again. One per line
# (asic/flow/routed_eco.sh writes them):
#   place <cell> <master> <x>         another cell of the same function, left edge at x (nm)
#   flip <cell>                       mirrored left to right in its place (check_neighbours.py)
#   clkswap <cell> <master>           the same for a clock cell of equal width
#   clock <register> <buffer>         clock pin to this buffer's output, further up its own branch
#   bufat <cell>/<pin> <master> <x> <y> <orient>   new buffer there, driving all loads of the pin
#   split <cell>/<pin> <master> <x> <y> <orient> <near> <cell>/<pin> ...
#                                     new buffer there, beside the load <near>, for only these loads
#   guide <cell>/<pin> <x0> <y0> <x1> <y1> ...   the net of this output only within these boxes (nm;
#                                     straighten.sh writes them, around macros)
# Every cell must land on free sites: this checks, nothing is legalised afterwards.
source [file join [file dirname $::env(ROUTED_EDITS_SCRIPT)] layout_edits_lib.tcl]
set edit_prefix eco
for {set eco_i 2} { [[ord::get_db_block] findNet ${edit_prefix}_net1] != "NULL" } {incr eco_i} { set edit_prefix eco$eco_i }
array set eco_net {}
proc eco_touch {inst} {
    foreach it [$inst getITerms] {
        set net [$it getNet]
        if { $net != "NULL" && ![$net isSpecial] } { eco_dirty $net; lappend ::eco_net([$net getName]) $inst }
    }
}
proc eco_dirty {net} {
    if { ![info exists ::eco_net([$net getName])] } { set ::eco_net([$net getName]) {} }
    if { [$net getWire] != "NULL" } { odb::dbWire_destroy [$net getWire] }
}
proc eco_guides {from to} {
    foreach g [$from getGuides] { odb::dbGuide_create $to [$g getLayer] [$g getViaLayer] [$g getBox] }
}
proc eco_place {name master x} {
    set i [edit_find $name]
    set y [lindex [$i getLocation] 1]
    puts "\[INFO\] ECO: $name [[$i getMaster] getName] -> $master"
    eco_touch $i
    if { ![$i swapMaster [edit_master $master]] } { error "ROUTED_EDITS: $name $master failed" }
    $i setLocation $x $y
}
proc eco_flip {name} {
    set i [edit_find $name]
    set at [$i getLocation]
    set to [dict get {R0 MY MY R0 MX R180 R180 MX} [$i getOrient]]
    eco_touch $i
    $i setOrient $to
    $i setLocation {*}$at
    puts "\[INFO\] ECO: $name flipped to $to"
}
proc eco_clkswap {name master} {
    set i [edit_find $name]
    set m [edit_master $master]
    if { [$m getWidth] > [[$i getMaster] getWidth] } { error "ROUTED_EDITS: $master is wider than $name" }
    eco_place $name $master [lindex [$i getLocation] 0]
}
proc eco_clock {reg buf} {
    set i [edit_find $reg]
    set old [[edit_term $i CLK] getNet]
    set new [[edit_term [edit_find $buf] X] getNet]
    # the guides of every net on the way lead from the new buffer to the register
    set net $old
    set way {}
    while { [$net getName] != [$new getName] } {
        lappend way $net
        set d [[$net getFirstOutput] getInst]
        set net [[edit_term $d {A CLK}] getNet]
        if { [llength $way] > 4 } { error "ROUTED_EDITS: $buf isn't above $reg" }
    }
    eco_dirty $old
    eco_dirty $new
    foreach n $way { eco_guides $n $new }
    edit_clock $reg $buf
    lappend ::eco_net([$new getName]) $i
}
proc eco_bufat {pin master x y orient} {
    set inst [edit_find [string range $pin 0 [string last / $pin]-1]]
    set net [[edit_term $inst [string range $pin [string last / $pin]+1 end]] getNet]
    eco_dirty $net
    set b [edit_buffer $pin $master]
    $b setOrient $orient
    $b setLocation $x $y
    set new [[edit_term $b X] getNet]
    eco_guides $net $new
    foreach n [list $net $new] { lappend ::eco_net([$n getName]) $inst $b }
    # corridor between the output and the buffer: the old guides start at the output
    lappend ::eco_corridor [list $net $inst $b] [list $new $inst $b]
}
proc eco_split {pin master x y orient near args} {
    set inst [edit_find [string range $pin 0 [string last / $pin]-1]]
    set net [[edit_term $inst [string range $pin [string last / $pin]+1 end]] getNet]
    set block [ord::get_db_block]
    eco_dirty $net
    set n [incr ::edit_count]
    set new [odb::dbNet_create $block ${::edit_prefix}_net$n]
    set b [odb::dbInst_create $block [edit_master $master] ${::edit_prefix}_buf$n]
    $b setOrient $orient
    $b setLocation $x $y
    $b setPlacementStatus PLACED
    foreach a $args {
        set t [edit_term [edit_find [string range $a 0 [string last / $a]-1]] [string range $a [string last / $a]+1 end]]
        if { [[$t getNet] getName] != [$net getName] } { error "ROUTED_EDITS: $a isn't driven by $pin" }
        odb::dbITerm_disconnect $t
        odb::dbITerm_connect $t $new
    }
    odb::dbITerm_connect [edit_term $b A] $net
    odb::dbITerm_connect [edit_term $b X] $new
    eco_guides $net $new
    lappend ::eco_net([$net getName]) $b
    lappend ::eco_net([$new getName]) $b
    lappend ::eco_corridor [list $net [edit_find $near] $b] [list $new [edit_find $near] $b]
    puts "\[INFO\] EDIT: buffer $master for [llength $args] of the loads of $pin"
}
# guides over the changed cells, on the grid of the existing ones (6.9um)
set eco_tech [ord::get_db_tech]
proc eco_box {net x0 y0 x1 y1} {
    set g 6900
    set r [odb::Rect r [expr {$x0/$g*$g}] [expr {$y0/$g*$g}] [expr {($x1/$g+1)*$g}] [expr {($y1/$g+1)*$g}]]
    foreach l {li1 met1 met2 met3} { set t [$::eco_tech findLayer $l]; odb::dbGuide_create $net $t $t $r }
}
proc eco_guide {pin args} {
    set inst [edit_find [string range $pin 0 [string last / $pin]-1]]
    set net [[edit_term $inst [string range $pin [string last / $pin]+1 end]] getNet]
    eco_dirty $net
    foreach g [$net getGuides] { odb::dbGuide_destroy $g }
    foreach {x0 y0 x1 y1} $args {
        set r [odb::Rect r $x0 $y0 $x1 $y1]
        foreach l {met1 met2 met3 met4} { set t [$::eco_tech findLayer $l]; odb::dbGuide_create $net $t $t $r }
    }
    foreach it [$net getITerms] { set r [$it getBBox]; eco_box $net [$r xMin] [$r yMin] [$r xMax] [$r yMax] }
}
set eco_corridor {}
set edit_f [open $::env(ROUTED_EDITS)]
foreach edit_l [split [read $edit_f] "\n"] {
    set edit_l [string trim [regsub {#.*} $edit_l ""]]
    if { $edit_l != "" } { eco_[lindex $edit_l 0] {*}[lrange $edit_l 1 end] }
}
close $edit_f

# also after a round of antenna repair, which writes new guides for the nets it changes
proc eco_cover {} {
    foreach {name insts} [array get ::eco_net] {
        set net [[ord::get_db_block] findNet $name]
        foreach i $insts { set b [$i getBBox]; eco_box $net [$b xMin] [$b yMin] [$b xMax] [$b yMax] }
    }
    foreach c $::eco_corridor {
        lassign $c net a b
        set p [$a getBBox]
        set q [$b getBBox]
        eco_box $net [expr {min([$p xMin],[$q xMin])}] [expr {min([$p yMin],[$q yMin])}] [expr {max([$p xMax],[$q xMax])}] [expr {max([$p yMax],[$q yMax])}]
    }
}
foreach name [array names eco_net] { set net [[ord::get_db_block] findNet $name]; if { [$net getWire] != "NULL" } { odb::dbWire_destroy [$net getWire] } }
eco_cover
set eco_n [array size eco_net]
puts "\[INFO\] ECO: $eco_n nets to route again"

# all on their row's sites, no overlaps
array set eco_site {}
foreach r [[ord::get_db_block] getRows] { set b [$r getBBox]; set eco_site([$b yMin]) [list [$b xMin] [$r getSpacing]] }
foreach i [[ord::get_db_block] getInsts] {
    set b [$i getBBox]
    if { [$b yMax]-[$b yMin] != 2720 } { continue }
    if { ![info exists eco_site([$b yMin])] } { error "ROUTED_EDITS: [$i getName] isn't on a row" }
    lassign $eco_site([$b yMin]) x0 step
    if { ([$b xMin]-$x0) % $step } { error "ROUTED_EDITS: [$i getName] at [$b xMin] is off its row's sites, every $step from $x0" }
}
array set eco_row {}
foreach i [[ord::get_db_block] getInsts] { set b [$i getBBox]; if { [$b yMax]-[$b yMin] == 2720 } { lappend eco_row([$b yMin]) [list [$b xMin] [$b xMax] [$i getName]] } }
foreach {y l} [array get eco_row] {
    set e 0
    set en ""
    foreach c [lsort -integer -index 0 $l] {
        if { [lindex $c 0] < $e } { error "ROUTED_EDITS: $en and [lindex $c 2] overlap" }
        lassign $c - e en
    }
}
