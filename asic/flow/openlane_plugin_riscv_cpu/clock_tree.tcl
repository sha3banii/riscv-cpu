# A shallow clock tree for CLOCK_TREE_NET (default user_clock2), planned by clock_tree.py.
# Needs an open database with parasitics set up. Optional environment:
#   CLOCK_TREE_EXTRA   file of "<clock pin> <ns>": registers that want their clock later
#   CLOCK_TREE_PARAMS  "name value ..." for clock_tree.py
#   CLOCK_TREE_LIB     liberty file with the delay tables
proc clock_tree_build {netname} {
    set b [ord::get_db_block]; set um [$b getDefUnits]; set db [ord::get_db]
    set work [expr {[info exists ::env(STEP_DIR)] ? $::env(STEP_DIR) : "/tmp"}]
    if { [info exists ::env(CLOCK_TREE_LIB)] } { set lib $::env(CLOCK_TREE_LIB) } else { set lib [lsearch -inline $::env(RSZ_CORNER_0) *sky130_fd_sc_hd__*] }
    set extra [dict create]
    if { [info exists ::env(CLOCK_TREE_EXTRA)] && $::env(CLOCK_TREE_EXTRA) ne "" } {
        set f [open $::env(CLOCK_TREE_EXTRA)]
        while { [gets $f l] >= 0 } { dict set extra [string map {\\ {}} [lindex [split $l] 0]] [lindex [split $l] 1] }
        close $f
    }
    set root [$b findNet $netname]
    set isgate {i { string match "*__dlclkp_*" [[$i getMaster] getName] }}
    # Gates that are always open: their registers go straight to the gate's own clock.
    set again 1; set dropped 0
    while { $again } {
        set again 0
        foreach i [$b getInsts] {
            if { ![apply $isgate $i] } { continue }
            set en [[$i findITerm GATE] getNet]
            if { $en eq "NULL" } { continue }
            set drv [$en getFirstOutput]
            if { $drv eq "NULL" || ![string match "*__conb_1" [[[$drv getInst] getMaster] getName]] || [[$drv getMTerm] getName] ne "HI" } { continue }
            set in [[$i findITerm CLK] getNet]; set out [[$i findITerm GCLK] getNet]
            foreach it [$out getITerms] { if { ![$it isOutputSignal] } { $it disconnect; $it connect $in } }
            odb::dbNet_destroy $out; odb::dbInst_destroy $i; incr dropped; set again 1
        }
    }
    # The registers and gates of this clock.
    set f [open $work/clock_tree.in w]
    if { [info exists ::env(CLOCK_TREE_PARAMS)] } { foreach {n v} $::env(CLOCK_TREE_PARAMS) { puts $f "param $n $v" } }
    set bt [lindex [$root getBTerms] 0]; set bb [$bt getBBox]
    puts $f "root $netname [expr {([$bb xMin] + [$bb xMax]) / 2.0 / $um}] [expr {([$bb yMin] + [$bb yMax]) / 2.0 / $um}]"
    set todo [list $root]; set nets {}; set gates {}
    while { [llength $todo] } {
        set n [lindex $todo 0]; set todo [lrange $todo 1 end]; lappend nets $n
        foreach it [$n getITerms] {
            if { [$it isOutputSignal] } { continue }
            set i [$it getInst]
            if { [apply $isgate $i] } {
                set o [[$i findITerm GCLK] getNet]
                puts $f "gate [$i getName] [$n getName] [$o getName]"; lappend gates $i; lappend todo $o; continue
            }
            lassign [$it getAvgXY] ok x y
            set name "[$i getName]/[[$it getMTerm] getName]"; set plain [string map {\\ {}} $name]
            set key "[[$i getMaster] getName]/[[$it getMTerm] getName]"
            if { ![info exists pincap($key)] } { set pincap($key) [expr {1000.0 * [get_property [lindex [get_lib_pins */$key] 0] capacitance]}]; puts "\[INFO\] $key: $pincap($key)fF" }
            set cap $pincap($key)
            puts $f "sink [$n getName] [$i getName] [[$it getMTerm] getName] [expr {$x / $um}] [expr {$y / $um}] $cap [expr {[dict exists $extra $plain] ? [dict get $extra $plain] : 0}]"
        }
    }
    close $f
    puts "\[INFO\] $dropped gates that were always open removed; [llength $gates] gates left"
    puts [exec python3 -I [file dirname $::clock_tree_script]/clock_tree.py $work/clock_tree.in $lib $work/clock_tree.out]
    # Build it: the old gates' enables go to their copies.
    foreach i $gates { dict set enable [$i getName] [[$i findITerm GATE] getNet] }
    foreach n $nets { foreach it [$n getITerms] { $it disconnect } }
    set f [open $work/clock_tree.out]; set made 0
    while { [gets $f l] >= 0 } {
        lassign [split $l] what a1 a2 a3 a4 a5 a6
        if { $what eq "node" } {
            set i [odb::dbInst_create $b [$db findMaster $a2] "clktree_$a1"]
            $i setOrient R0; $i setLocation [expr {int($a3 * $um)}] [expr {int($a4 * $um)}]; $i setPlacementStatus PLACED; $i setSourceType TIMING
            set o [odb::dbNet_create $b "clktree_n$a1"]; $o setSigType CLOCK; set drives($a1) $o
            set g [expr {$a6 ne "-"}]
            [$i findITerm [expr {$g ? "CLK" : "A"}]] connect [expr {$a5 eq "-" ? $root : $drives($a5)}]
            [$i findITerm [expr {$g ? "GCLK" : "X"}]] connect $o
            if { $g } { [$i findITerm GATE] connect [dict get $enable $a6] }
            incr made
        } elseif { $what eq "size" } { if { $a3 == 1 } { lappend last $a1 }
        } else { [[$b findInst $a2] findITerm $a3] connect $drives($a1) }
    }
    close $f
    foreach i $gates { odb::dbInst_destroy $i }
    foreach n $nets { if { $n ne $root } { odb::dbNet_destroy $n } }
    puts "\[INFO\] $netname: $made cells placed"
    # Even out what the plan missed, twice.
    set_propagated_clock [all_clocks]
    foreach pass {1 2} {
        estimate_parasitics -placement
        set f [open $work/clock_tree.at w]
        foreach n $last {
            set o [[$drives($n) getFirstOutput] getMTerm]
            puts $f "$n [get_property [get_pins clktree_$n/[$o getName]] arrival_max_rise]"
        }
        close $f
        puts [exec python3 -I [file dirname $::clock_tree_script]/clock_tree.py trim $work/clock_tree.out $lib $work/clock_tree.at $work/clock_tree.swaps]
        set f [open $work/clock_tree.swaps]
        while { [gets $f l] >= 0 } { replace_cell clktree_[lindex $l 0] [lindex $l 1] }
        close $f
        # the second pass starts from the new cells
        exec python3 -I -c "import sys
o, w = sys.argv\[1:3\]; c = dict(l.split() for l in open(w)); r = \[\]
for l in open(o):
    f = l.split()
    if f\[0\] == 'node' and f\[1\] in c: f\[2\] = c\[f\[1\]\]
    r.append(' '.join(f))
open(o, 'w').write(chr(10).join(r) + chr(10))" $work/clock_tree.out $work/clock_tree.swaps
    }
}
