# Sign-off timing on extracted wires, one corner. Run by signoff_sta.sh.
foreach l [split $::env(LIBS)] { read_liberty $l }
read_verilog $::env(NETLIST)
link_design user_project_wrapper
read_sdc $::env(SDC)
set_propagated_clock [all_clocks]
read_spef $::env(SPEF)
puts "ANNOTATION"
report_parasitic_annotation -report_unannotated
puts "END_ANNOTATION"
puts "RESULT setup [worst_slack -max] tns [total_negative_slack -max] hold [worst_slack -min] holdtns [total_negative_slack -min]"
if { [info exists ::env(ECO)] && $::env(ECO) != "" } {
    foreach pair $::env(ECO) { lassign [split $pair =] i m; replace_cell $i $m }
    puts "AFTER_ECO setup [worst_slack -max] tns [total_negative_slack -max] hold [worst_slack -min] holdtns [total_negative_slack -min]"
}
puts "SETUP"
report_checks -path_delay max -group_path_count 1000 -fields {slew cap fanout} -format full_clock_expanded -digits 4
puts "HOLD"
report_checks -path_delay min -group_path_count 1000 -fields {slew cap fanout} -format full_clock_expanded -digits 4
puts "LIMITS"
report_check_types -max_slew -max_cap -violators
puts "DONE"
exit
