# nn_accel as a block of its own. Its pins connect inside the chip, so the
# delays stand for the logic on the other side (slow corner):
#   inputs   registers of the core and the data memory plus wires: 2.5ns
#            (1.5ns before wires in the whole chip, asic/power/soc_sta.sh)
#   outputs  dmem_banked's port multiplexer and the SRAM's setup time: 4.0ns
# The other side's flip-flops hang on the same clock tree. "io" is a clock with
# that tree's delay, about 1.4ns typical; the tree takes about 1.1ns longer in
# the slow corner, which one SDC file for all corners can only express in the
# delays: +1.1 on the inputs, -1.1 on the outputs. Without this the tools pad
# every input against hold violations that do not exist on the chip.
create_clock [get_ports clk_i] -name clk_i -period $::env(CLOCK_PERIOD)
create_clock -name io -period $::env(CLOCK_PERIOD)
set_clock_latency 1.4 [get_clocks clk_i]            ;# until the tree exists
set_clock_latency -source 1.4 [get_clocks io]
set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [all_clocks]
set_clock_transition $::env(CLOCK_TRANSITION_CONSTRAINT) [get_clocks clk_i]
set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
if { [info exists ::env(MAX_TRANSITION_CONSTRAINT)] } { set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design] }
set_driving_cell -lib_cell sky130_fd_sc_hd__buf_4 [all_inputs]
set_load 0.05 [all_outputs]
set_input_delay -max 3.6 -clock io [get_ports {rst_ni core_* mem_rdata_i*}]
set_input_delay -min 1.6 -clock io [get_ports {rst_ni core_* mem_rdata_i*}]
set_output_delay -max 2.9 -clock io [get_ports {mem_*_o* busy_o}]
set_output_delay -min 0.0 -clock io [get_ports {mem_*_o* busy_o}]
