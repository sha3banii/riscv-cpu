# nn_accel as a block of its own. Its pins connect inside the chip, so the
# delays stand for the logic on the other side (slow corner):
#   inputs   registers of the core and the data memory, plus wires
#   outputs  dmem_banked's port multiplexer and the SRAM's setup time
create_clock [get_ports clk_i] -name clk_i -period $::env(CLOCK_PERIOD)
set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [get_clocks clk_i]
set_clock_transition $::env(CLOCK_TRANSITION_CONSTRAINT) [get_clocks clk_i]
set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
if { [info exists ::env(MAX_TRANSITION_CONSTRAINT)] } { set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design] }
set_driving_cell -lib_cell sky130_fd_sc_hd__buf_4 [all_inputs]
set_load 0.05 [all_outputs]
set_input_delay -max 3.0 -clock clk_i [get_ports {rst_ni core_* mem_rdata_i*}]
set_input_delay -min 0.5 -clock clk_i [get_ports {rst_ni core_* mem_rdata_i*}]
set_output_delay -max 4.0 -clock clk_i [get_ports {mem_*_o* busy_o}]
set_output_delay -min 0.0 -clock clk_i [get_ports {mem_*_o* busy_o}]
