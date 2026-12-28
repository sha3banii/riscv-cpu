# See clock_plan.sh. env: STEP, PDK_LIB, RC, PERIODS, CAP, OUT
#
# The least delay each register's clock needs for a given cycle: every register whose data
# is late gets its clock that much later, which makes the next one's data later, and so on
# until nothing is late or a delay reaches CAP. Hold is left to the hold repair.
source $::env(STEP)/_env.tcl
set ::env(SCRIPTS_DIR) [exec python3 -c "import openlane, os; print(os.path.dirname(openlane.__file__))"]/scripts
foreach l $::env(PDK_LIB) { read_liberty $l }
read_db $::env(STEP)/$::env(DESIGN_NAME).odb
read_sdc $::env(STEP)/$::env(DESIGN_NAME).sdc
set_propagated_clock [all_clocks]
set ::env(LAYERS_RC) $::env(RC)
set ::tech [[ord::get_db] getTech]
source $::env(SCRIPTS_DIR)/openroad/common/set_rc.tcl
if { [info exists ::env(ROUTED)] && $::env(ROUTED) == 1 } {
    set ::env(STEP_DIR) /tmp
    source $::env(SCRIPTS_DIR)/openroad/common/grt.tcl
    estimate_parasitics -global_routing
} else { estimate_parasitics -placement }
set ck [get_clocks user_clock2]
set T [get_property $ck period]
proc wp {} { global ck; lindex [find_timing_paths -path_delay max -group_count 1 -from $ck -to $ck] 0 }
proc show {m} { global T; set p [wp]; puts "$m cycle [format %.3f [expr {$T-[get_property $p slack]}]] [get_full_name [get_property $p startpoint]] -> [get_full_name [get_property $p endpoint]]"; flush stdout }
show propagated
# arrival of every register clock pin
set A [dict create]; set of [dict create]; set gate [dict create]
foreach c [all_registers -clock_pins -clock user_clock2] {
  set i [get_cells -of_objects $c]; set n [get_full_name $c]
  dict set of [get_full_name $i] $n
  if {[string match *dlclkp* [get_property $i ref_name]]} { dict set gate $n 1 }
}
foreach c [all_registers -clock_pins -clock user_clock2] {
  set n [get_full_name $c]; set a [get_property $c arrival_max_rise]
  if {![string is double -strict $a]} { set a 0 }
  dict set A $n $a
}
set v [lsort -real [dict values $A]]; set k [llength $v]
puts "registers $k arrival min [lindex $v 0] 10% [lindex $v [expr {$k/10}]] median [lindex $v [expr {$k/2}]] 90% [lindex $v [expr {$k*9/10}]] max [lindex $v end]"

# gate -> its register clock pins, register -> its gate
set b [ord::get_db_block]
foreach g [dict keys $gate] {
  set kids {}
  foreach it [[[[$b findInst [file dirname $g]] findITerm GCLK] getNet] getITerms] { if {![$it isOutputSignal]} { set k [string map {\\ {}} "[[$it getInst] getName]/[[$it getMTerm] getName]"]; lappend kids $k; set gof($k) $g } }
  set kidsof($g) $kids
}
unset_propagated_clock $ck
foreach {n a} $A { set_clock_latency $a [get_pins $n] }
proc raise {n l} { global L A kidsof; dict set L $n $l; set_clock_latency [expr {[dict get $A $n]+$l}] [get_pins $n]
  if {[info exists kidsof($n)]} { foreach k $kidsof($n) { if {[dict exists $A $k] && (![dict exists $L $k] || [dict get $L $k] < $l)} { raise $k $l } } } }
foreach P $::env(PERIODS) {
  set L [dict create]; set left -1; array unset stuck
  for {set it 0} {$it < 40} {incr it} {
    set ps [find_timing_paths -path_delay max -group_count 20000 -endpoint_count 1 -slack_max [expr {$T-$P-0.002}] -from $ck -to $ck]
    set viol 0; set moved 0
    set rows {}
    foreach p $ps { lappend rows [list [get_full_name [get_property $p startpoint]] [get_full_name [get_property $p endpoint]] [get_property $p slack]] }
    foreach r $rows {
      lassign $r sp ep sl; set i [file dirname $ep]
      if {![dict exists $of $i]} { continue }
      set n [dict get $of $i]; set l [expr {[dict exists $L $n] ? [dict get $L $n] : 0}]
      # with ideal clocks a gate is checked as if its clock came at 0
      if {[dict exists $gate $n]} { set sl [expr {$sl + [dict get $A $n] + $l}] }
      set need [expr {$T-$P-$sl}]; if {$need <= 0.002} continue
      incr viol
      if {$l >= $::env(CAP)-0.001} { set stuck($sp->$ep) [format %.2f $need]; continue }
      raise $n [expr {min($l+$need, $::env(CAP))}]; incr moved
    }
    if {$moved == 0} break
  }
  set v [lsort -real [dict values $L]]
  puts "period $P: rounds $it, still short $viol, shifted [llength $v], median [lindex $v [expr {[llength $v]/2}]], most [lindex $v end]"; flush stdout
  if {$viol} { set k 0; foreach {a c} [array get stuck] { puts "   $c $a"; if {[incr k]>=6} break } }
  if {$viol} break
  set f [open $::env(OUT) w]; foreach {n l} $L { puts $f "$n $l" }; close $f
  foreach {n l} $L { set_clock_latency [dict get $A $n] [get_pins $n] }
}
exit
