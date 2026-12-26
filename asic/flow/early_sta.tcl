# See early_sta.sh. env: STEP (step directory), MODE (placed|routed), PDK_LIB
source $::env(STEP)/_env.tcl
set ::env(SCRIPTS_DIR) [exec python3 -c "import openlane, os; print(os.path.dirname(openlane.__file__))"]/scripts
set top $::env(DESIGN_NAME)
foreach l $::env(PDK_LIB) { read_liberty $l }      ;# cells, then macros
read_db $::env(STEP)/$top.odb
read_sdc $::env(STEP)/$top.sdc
set_propagated_clock [all_clocks]
if { [info exists ::env(RC)] && $::env(RC) != "" } { set ::env(LAYERS_RC) $::env(RC) }
set ::tech [[ord::get_db] getTech]
source $::env(SCRIPTS_DIR)/openroad/common/set_rc.tcl
if { $::env(MODE) == "routed" } {
    set ::env(STEP_DIR) /tmp
    source $::env(SCRIPTS_DIR)/openroad/common/grt.tcl
    estimate_parasitics -global_routing
} else { estimate_parasitics -placement }
puts "RESULT period $::env(CLOCK_PERIOD) setup [worst_slack -max] hold [worst_slack -min]"
puts "SLEW"
report_check_types -max_slew -violators
puts "PATHS"
report_checks -path_delay max -group_count 1500 -format full -fields {fanout slew cap net} -digits 6
exit
