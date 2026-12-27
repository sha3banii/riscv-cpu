# Copied from OpenLane 2 (openlane2 a7b0e6d) scripts/openroad/cts.tcl,
# Apache-2.0 (original copyright header below); blocks added, marked
# "riscv-cpu".
# Copyright 2020-2022 Efabless Corporation
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
source $::env(SCRIPTS_DIR)/openroad/common/resizer.tcl

load_rsz_corners
read_current_odb

# set rc values
source $::env(SCRIPTS_DIR)/openroad/common/set_rc.tcl
estimate_parasitics -placement

# Clone clock tree inverters next to register loads
# so cts does not try to buffer the inverted clocks.
repair_clock_inverters

puts "\[INFO\] Configuring cts characterization…"
set cts_characterization_args [list]
if { [info exists ::env(CTS_MAX_CAP)] } {
    lappend cts_characterization_args -max_cap [expr {$::env(CTS_MAX_CAP) * 1e-12}]; # pF -> F
}
if { [info exists ::env(CTS_MAX_SLEW)] } {
    lappend cts_characterization_args -max_slew [expr {$::env(CTS_MAX_SLEW) * 1e-9}]; # ns -> S
}
configure_cts_characterization {*}$cts_characterization_args

puts "\[INFO\] Performing clock tree synthesis…"
puts "\[INFO\] Looking for the following net(s): $::env(CLOCK_NET)"
puts "\[INFO\] Running Clock Tree Synthesis…"

set arg_list [list]

lappend arg_list -buf_list $::env(CTS_CLK_BUFFERS)
lappend arg_list -root_buf $::env(CTS_ROOT_BUFFER)
lappend arg_list -sink_clustering_size $::env(CTS_SINK_CLUSTERING_SIZE)
lappend arg_list -sink_clustering_max_diameter $::env(CTS_SINK_CLUSTERING_MAX_DIAMETER)
lappend arg_list -sink_clustering_enable
if { $::env(CTS_DISTANCE_BETWEEN_BUFFERS) != 0 } {
    lappend arg_list -distance_between_buffers $::env(CTS_DISTANCE_BETWEEN_BUFFERS)
}

if { $::env(CTS_DISABLE_POST_PROCESSING) } {
    lappend arg_list -post_cts_disable
}

# riscv-cpu: with clock gates (the accelerator's), balance the levels across them,
# unless CTS_BALANCE=0 in the environment: it takes thousands of buffers.
foreach inst [[ord::get_db_block] getInsts] {
    if { [info exists ::env(CTS_BALANCE)] && $::env(CTS_BALANCE) == 0 } { break }
    if { [string match "*__dlclkp_*" [[$inst getMaster] getName]] } { lappend arg_list -balance_levels; break }
}
# riscv-cpu: CLOCK_TREE=<net> builds that clock's tree with clock_tree.tcl; TritonCTS
# does the others.
if { [info exists ::env(CLOCK_TREE)] && $::env(CLOCK_TREE) ne "" } {
    set ::clock_tree_script $::env(CLOCK_TREE_SCRIPT)
    source $::clock_tree_script
    clock_tree_build $::env(CLOCK_TREE)
    set rest {}
    foreach n $::env(CLOCK_NET) { if { $n ne $::env(CLOCK_TREE) } { lappend rest $n } }
    lappend arg_list -clk_nets $rest
}
clock_tree_synthesis {*}$arg_list

set_propagated_clock [all_clocks]

estimate_parasitics -placement
puts "\[INFO\] Repairing long wires on clock nets…"
# CTS leaves a long wire from the pad to the clock tree root.
repair_clock_nets -max_wire_length $::env(CTS_CLK_MAX_WIRE_LENGTH)
if { [info exists ::env(CLOCK_TREE)] && $::env(CLOCK_TREE) ne "" } {
    # riscv-cpu: the enables of the copied clock gates.
    estimate_parasitics -placement
    repair_design -verbose
}

# riscv-cpu: a clkbuf_8 that feeds three or more SRAM clock pins drives long
# wires and misses the 1.5ns slew limit at SS (runs/c7, c8); use a clkbuf_16.
foreach net [[ord::get_db_block] getNets] {
    set srams 0
    foreach it [$net getITerms] {
        if { [[$it getMTerm] getName] eq "CLKin" } { incr srams }
    }
    if { $srams < 3 } { continue }
    set drv [$net getFirstOutput]
    if { $drv eq "NULL" } { continue }
    set inst [$drv getInst]
    if { [[$inst getMaster] getName] eq "sky130_fd_sc_hd__clkbuf_8" } {
        puts "\[INFO\] [$inst getName] drives $srams SRAM clocks: clkbuf_8 -> clkbuf_16"
        replace_cell [$inst getName] sky130_fd_sc_hd__clkbuf_16
    }
}

estimate_parasitics -placement
write_views

puts "\[INFO\] Legalizing…"
source $::env(SCRIPTS_DIR)/openroad/common/dpl.tcl

estimate_parasitics -placement


write_views

puts "%OL_CREATE_REPORT cts.rpt"
report_cts
puts "%OL_END_REPORT"
