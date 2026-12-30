# Part of routed_eco.sh. Walks the worst setup paths at -40C on extracted wires and
# exchanges cells in place (other sizes, delay cells for buffers, delays in the clock
# tree) wherever the sum of the violations at PERIOD falls and hold in the fast corner,
# with minimum wires, stays: at least HM ns through the new cell, overall no worse.
set W $::env(ROOT); set S $::env(WORK)
set L $::env(PDK_ROOT)/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__; set V $W/asic/cf_sram/vendor/lib/CF_SRAM_1024x32_
foreach f [list ${L}ss_n40C_1v60.lib ${V}ss_160V_n40C.lib ${L}ff_n40C_1v95.lib [glob ${V}ff_195V_n40C.lib]] { read_liberty $f; }
read_verilog $S/nl.v; link_design user_project_wrapper
read_spef -name max $S/max.spef; read_spef -name min $S/min.spef
define_scene cold -liberty [list ${L}ss_n40C_1v60.lib ${V}ss_160V_n40C.lib] -spef max
define_scene fast -liberty [list ${L}ff_n40C_1v95.lib ${V}ff_195V_n40C.lib] -spef min
foreach {k v} [list TIME_DERATING_CONSTRAINT 5 CLOCK_PERIOD $::env(PERIOD) CLOCK_UNCERTAINTY_CONSTRAINT .25 CLOCK_TRANSITION_CONSTRAINT .15 MAX_FANOUT_CONSTRAINT 1000 MAX_TRANSITION_CONSTRAINT 1.5 OUTPUT_CAP_LOAD 33.442 MAX_CAPACITANCE_CONSTRAINT 10] { set ::env($k) $v }
read_sdc $::env(SDC); set_propagated_clock [all_clocks]
# cells the PDK lists as failing DRC (and2_0, or2_0, buf_16, mux4_4, ...) are never used
foreach l [split [read [open $::env(PDK_ROOT)/sky130A/libs.tech/openlane/sky130_fd_sc_hd/drc_exclude.cells]]] { set bad([string trim $l]) 1 }
foreach l [split [read [open $S/widths.txt]] \n] { if {[llength $l]==2 && ![info exists bad([lindex $l 0])]} { set width([lindex $l 0]) [lindex $l 1] } }
foreach l [split [read [open $S/free.txt]] \n] { if {[llength $l]==8} { set fr([lindex $l 0]) [lrange $l 1 end] } }
foreach mv [expr {[info exists ::env(MOVES)]?$::env(MOVES):""}] {
  lassign [split $mv =] r b; set rp [get_pins [string map {\\ \\\\ \[ \\\[ \] \\\]} $r]/CLK]
  set on [get_nets -of_objects $rp]; set nn [get_nets -of_objects [get_pins $b/X]]
  disconnect_pin $on $rp; connect_pin $nn $rp; puts "MOVE $r $b from [get_full_name $on] to [get_full_name $nn]"
}
set_propagated_clock [all_clocks]
proc now {} { return [clock seconds] }
set t0 [now]; foreach mv [expr {[info exists ::env(FORCE)]?$::env(FORCE):""}] { lassign [split $mv =] r m
  set q [string map {\\ \\\\ \[ \\\[ \] \\\]} $r]; set c [get_cells $q]; if {$c eq ""} {error "no $r"}
  replace_cell $c sky130_fd_sc_hd__$m; puts "KEEP place $r sky130_fd_sc_hd__$m [lindex $fr($r) 4]"
  lassign $fr($r) lf rf w - x ln rn; set nw $width(sky130_fd_sc_hd__$m); set rf [expr {$rf+$w-$nw}]
  if {$rf<0} {error "no room for $r"}
  set fr($r) [list $lf $rf $nw sky130_fd_sc_hd__$m $x $ln $rn]; if {[info exists fr($rn)]} {set fr($rn) [lreplace $fr($rn) 0 0 $rf]}
}
set tns [total_negative_slack -max]; set hold0 [worst_slack -min]
puts "ECO start wns [worst_slack -max] tns $tns hold $hold0"
set HM [expr {[info exists ::env(HOLDMIN)]?$::env(HOLDMIN):0.03}]
proc hold_through {cell} {
  set out [get_pins -of_objects $cell -filter "direction==output"]
  set p [lindex [find_timing_paths -path_delay min -through $out] 0]
  if {$p eq "NULL" || $p eq ""} {return 9}; return [get_property $p slack]
}
# slowest edge at the outputs: no exchange may push it over the limit
proc out_slew {cell} {
  set s 0; foreach p [get_pins -of_objects $cell -filter "direction==output"] { foreach k {slew_max_rise slew_max_fall} { set v [get_property $p $k]; if {[string is double -strict $v] && $v>$s} {set s $v} } }
  return $s
}
proc cands {m w} {
  global width
  if {[regexp {__(dlygate|dlymetal|clkdlybuf|buf_|clkbuf_)} $m]} { set l {buf_1 buf_2 buf_4 buf_6 buf_8 buf_12 buf_16 clkbuf_4 clkbuf_8}
    set r {}; foreach x $l { set n sky130_fd_sc_hd__$x; if {$n ne $m && [info exists width($n)] && $width($n)<=$w} {lappend r $n} }; return $r }
  if {![regexp {^(.*)_(\d+)$} $m -> b s]} {return {}}
  set r {}; foreach z {0 1 2 4 8 16} { set n ${b}_$z; if {$n ne $m && [info exists width($n)] && $width($n)<=$w} {lappend r $n} }; return $r
}
set changes {}; array set dead {}; array set orig {}
proc clkpass {} {
  global tns hold0 t0
  foreach c [get_cells clktree_*] {
    set m [get_property $c ref_name]
    if {![regexp {__clkdlybuf} $m]} continue
    set bt $tns; set bm ""
    foreach z {clkbuf_1 clkdlybuf4s25_1 clkdlybuf4s50_1} { set n sky130_fd_sc_hd__$z
      if {$n eq $m} continue
      replace_cell $c $n
      if {[total_negative_slack -max] > $bt+0.05 && [worst_slack -min] >= $hold0-0.0005} { set nb [lindex [find_timing_paths -path_delay min -through [get_pins [get_full_name $c]/X]] 0]; set bt [total_negative_slack -max]; set bm $n } }
    if {$bm eq ""} {replace_cell $c $m; continue}
    replace_cell $c $bm; set tns $bt; puts "KEEP clkswap [get_full_name $c] $bm - $m tns [format %.2f $bt] wns [format %.3f [worst_slack -max]] t [expr {[now]-$t0}]"; flush stdout
  }
}
# Earlier clock for whatever starts the slowest paths: the register itself, or if a clock
# gate drives it, that gate with all its registers (nothing ever moves across a gate, so
# the function stays). One buffer up; kept if the violations fall by 0.3ns in sum (each
# move routes clock wires again, which this can't see) and hold stays over HM.
proc driver {pin} { foreach q [get_pins -of_objects [get_nets -of_objects $pin]] { if {[get_property $q direction] eq "output"} {return $q} }; return "" }
proc movepass {} {
  global tns hold0 HM t0
  array set tried {}; set floor [expr {min($hold0,$HM)}]; set more 1
  while {$more} {
    set more 0
    set starts {} ;# names first: an edit makes the path objects invalid
    foreach p [find_timing_paths -path_delay max -group_path_count 400 -unique_paths_to_endpoint -slack_max 0] {
      set n [get_full_name [get_property $p startpoint]]; set r [string range $n 0 [string last / $n]-1]
      if {[lsearch -exact $starts $r]<0} {lappend starts $r} }
    foreach r $starts {
      set c [get_pins -quiet [string map {\\ \\\\ \[ \\\[ \] \\\]} $r]/CLK]; if {$c eq ""} continue
      set d [driver $c]; if {$d eq ""} continue
      set i [get_cells -of_objects $d]
      if {[regexp {__dlclkp} [get_property $i ref_name]]} { set r [get_full_name $i]; set c [get_pins [string map {\\ \\\\ \[ \\\[ \] \\\]} $r]/CLK]; set d [driver $c]; if {$d eq ""} continue; set i [get_cells -of_objects $d] }
      if {[info exists tried($r)]} continue
      set tried($r) 1; set more 1
      if {![regexp {__(clk)?buf_} [get_property $i ref_name]]} continue
      set a [get_pins [string map {\[ \\\[ \] \\\]} [get_full_name $i]]/A]; set u [driver $a]; if {$u eq ""} continue
      set ui [get_cells -of_objects $u]; if {![regexp {__(clk)?buf_} [get_property $ui ref_name]]} continue
      set on [get_nets -of_objects $c]; set nn [get_nets -of_objects $u]
      disconnect_pin $on $c; connect_pin $nn $c
      set t [total_negative_slack -max]; set h [worst_slack -min]
      if {$t > $tns+0.3 && $h >= $floor} { set tns $t; if {$h<$hold0} {set hold0 $h}
        puts "MOVE [string map {\\ {}} $r] [get_full_name $ui] tns [format %.2f $t] wns [format %.3f [worst_slack -max]] hold [format %.3f $h] t [expr {[clock seconds]-$t0}]"; flush stdout
      } else { puts "no move $r tns [format %.2f $t] hold [format %.3f $h]"; disconnect_pin $nn $c; connect_pin $on $c }
    }
  }
}
if {[info exists ::env(MOVEPASS)]} { movepass; puts "movepass t [expr {[now]-$t0}]" }
if {[info exists ::env(CLKPASS)]} { puts "delay cells [llength [get_cells clktree_*]]"; clkpass; puts "clkpass t [expr {[now]-$t0}]" }
set round 0
while {[now]-$t0 < $::env(SECS)} {
  incr round
  # first path with a cell not yet exhausted
  set paths [find_timing_paths -path_delay max -group_path_count 150 -slack_max 0]
  set todo {}
  foreach p $paths {
    set l {}
    foreach pt [get_property $p points] { set pin [get_property $pt pin]; if {$pin eq "NULL" || $pin eq ""} continue
      set fn [get_full_name $pin]; set k [string last / $fn]; if {$k<0} continue; set n [string map {\\ ""} [string range $fn 0 $k-1]]
      if {[string match "clktree_*" $n] || [regexp {^wire\d$} $n] || ![info exists fr($n)] || [info exists dead($n)]} continue
      if {[lsearch -exact $l $n]<0} {lappend l $n} }
    if {[llength $l]} {set todo $l; break}
  }
  if {![llength $todo]} {puts "ECO nothing left"; break}
  set gain 0
  foreach n $todo {
    lassign $fr($n) lf rf w m x ln rn
    set dead($n) 1
    if {[regexp {__(df|dl[cxr]|sdf|einv|ebuf|diode|conb)} $m] && ![regexp {__dfxtp_} $m]} continue
    set cell [get_cells [string map {\\ \\\\ \[ \\\[ \] \\\]} $n]]
    if {$cell eq ""} { set cell [get_cells $n] }
    if {$cell eq ""} {puts "no cell $n"; continue}
    set bt $tns; set bm ""; set sl [expr {max(1.4,[out_slew $cell])}]
    foreach c [cands $m [expr {$w+$lf+$rf}]] {
      if {[catch {replace_cell $cell $c}]} continue
      set t [total_negative_slack -max]
      if {$t > $bt + 0.02 && [worst_slack -min] >= $hold0-0.0005 && [hold_through $cell] >= $HM && [out_slew $cell] <= $sl} { set bt $t; set bm $c }
    }
    if {$bm eq ""} { replace_cell $cell $m; continue }
    replace_cell $cell $bm
    set nw $width($bm); set need [expr {$nw-$w-$rf}]; if {$need<0} {set need 0}
    set nx [expr {$x-$need}]
    puts "KEEP place $n $bm $nx $m tns [format %.2f $bt] wns [format %.3f [worst_slack -max]] t [expr {[now]-$t0}]"; flush stdout
    set lf [expr {$lf-$need}]; set rf [expr {$x+$w+$rf-$nx-$nw}]
    set fr($n) [list $lf $rf $nw $bm $nx $ln $rn]
    if {[info exists fr($ln)]} {set fr($ln) [lreplace $fr($ln) 1 1 $lf]}
    if {[info exists fr($rn)]} {set fr($rn) [lreplace $fr($rn) 0 0 $rf]}
    set tns $bt; set gain 1
  }
  if {$gain && $round%5==0} { array unset dead }
}
report_checks -path_delay max -fields {slew cap fanout} -group_path_count 300 -unique_paths_to_endpoint -slack_max 0
puts LIMITS
report_check_types -max_slew -max_cap -violators
report_checks -path_delay min -fields {slew cap fanout}
puts "ECO end wns [worst_slack -max] tns [total_negative_slack -max] hold [worst_slack -min] rounds $round t [expr {[now]-$t0}]"
exit
