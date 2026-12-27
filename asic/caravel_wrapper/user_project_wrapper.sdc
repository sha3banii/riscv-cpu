# user_project_wrapper: the core on user_clock2, Wishbone on wb_clk_i.
create_clock [get_ports user_clock2] -name user_clock2 -period $::env(CLOCK_PERIOD)
create_clock [get_ports wb_clk_i] -name wb_clk_i -period 25
# Unrelated clocks: every crossing is a two-flop synchronizer or data held
# stable by the toggle handshake (docs/caravel_soc.md).
set_clock_groups -asynchronous -group {user_clock2} -group {wb_clk_i}
set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [all_clocks]
set_clock_transition $::env(CLOCK_TRANSITION_CONSTRAINT) [all_clocks]
# On-chip variation: cells and wires of one path up to 5% slower, of the other up to
# 5% faster than the corner (OpenLane's default figure; its own constraints file sets it).
set_timing_derate -early [expr {1 - $::env(TIME_DERATING_CONSTRAINT) / 100.0}]
set_timing_derate -late [expr {1 + $::env(TIME_DERATING_CONSTRAINT) / 100.0}]

set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
if { [info exists ::env(MAX_TRANSITION_CONSTRAINT)] } { set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design] }
if { [info exists ::env(MAX_CAPACITANCE_CONSTRAINT)] } { set_max_capacitance $::env(MAX_CAPACITANCE_CONSTRAINT) [current_design] }
set_load [expr $::env(OUTPUT_CAP_LOAD) / 1000.0] [all_outputs]

# From Caravel's base_user_project_wrapper.sdc (measured on the harness):
# clock edges, source latency, and the management side's I/O delays.
set_input_transition 0.13 [get_ports user_clock2]
set_input_transition 0.61 [get_ports wb_clk_i]
set_clock_latency -source -max 5.57 [get_clocks wb_clk_i]
set_clock_latency -source -min 4.65 [get_clocks wb_clk_i]
set_input_delay 12.5 -clock [get_clocks {wb_clk_i}] [get_ports {wb_rst_i}]
set_multicycle_path -setup 2 -through [get_ports {wbs_ack_o wbs_cyc_i wbs_stb_i}]
set_multicycle_path -hold 1 -through [get_ports {wbs_ack_o wbs_cyc_i wbs_stb_i}]
set_input_delay -max 1.87 -clock [get_clocks {wb_clk_i}] [get_ports {la_data_in[*]}]
set_input_delay -max 1.89 -clock [get_clocks {wb_clk_i}] [get_ports {la_oenb[*]}]
set_input_delay -max 3.17 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_sel_i[*]}]
set_input_delay -max 3.74 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_we_i}]
set_input_delay -max 3.89 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_adr_i[*]}]
set_input_delay -max 4.13 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_stb_i}]
set_input_delay -max 4.61 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_dat_i[*]}]
set_input_delay -max 4.74 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_cyc_i}]
set_input_delay -min 0.18 -clock [get_clocks {wb_clk_i}] [get_ports {la_data_in[*]}]
set_input_delay -min 0.3  -clock [get_clocks {wb_clk_i}] [get_ports {la_oenb[*]}]
set_input_delay -min 0.79 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_adr_i[*]}]
set_input_delay -min 1.04 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_dat_i[*]}]
set_input_delay -min 1.19 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_sel_i[*]}]
set_input_delay -min 1.65 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_we_i}]
set_input_delay -min 1.69 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_cyc_i}]
set_input_delay -min 1.86 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_stb_i}]
set_input_transition -max 0.14  [get_ports {wbs_we_i}]
set_input_transition -max 0.15  [get_ports {wbs_stb_i}]
set_input_transition -max 0.17  [get_ports {wbs_cyc_i}]
set_input_transition -max 0.18  [get_ports {wbs_sel_i[*]}]
set_input_transition -max 0.38  [get_ports {io_in[*]}]
set_input_transition -max 0.84  [get_ports {wbs_dat_i[*]}]
set_input_transition -max 0.86  [get_ports {la_data_in[*]}]
set_input_transition -max 0.92  [get_ports {wbs_adr_i[*]}]
set_input_transition -max 0.97  [get_ports {la_oenb[*]}]
set_input_transition -min 0.05  [get_ports {io_in[*]}]
set_input_transition -min 0.06  [get_ports {la_oenb[*]}]
set_input_transition -min 0.07  [get_ports {la_data_in[*]}]
set_input_transition -min 0.07  [get_ports {wbs_adr_i[*]}]
set_input_transition -min 0.07  [get_ports {wbs_dat_i[*]}]
set_input_transition -min 0.09  [get_ports {wbs_cyc_i}]
set_input_transition -min 0.09  [get_ports {wbs_sel_i[*]}]
set_input_transition -min 0.09  [get_ports {wbs_we_i}]
set_input_transition -min 0.15  [get_ports {wbs_stb_i}]
set_output_delay -max 0.7  -clock [get_clocks {wb_clk_i}] [get_ports {user_irq[*]}]
set_output_delay -max 1.0  -clock [get_clocks {wb_clk_i}] [get_ports {la_data_out[*]}]
set_output_delay -max 3.62 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_dat_o[*]}]
set_output_delay -max 8.41 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_ack_o}]
set_output_delay -min 0    -clock [get_clocks {wb_clk_i}] [get_ports {la_data_out[*]}]
set_output_delay -min 0    -clock [get_clocks {wb_clk_i}] [get_ports {user_irq[*]}]
set_output_delay -min 1.13 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_dat_o[*]}]
set_output_delay -min 1.37 -clock [get_clocks {wb_clk_i}] [get_ports {wbs_ack_o}]

# Debug outputs from the core domain, sampled by software: not timed.
set_false_path -from [get_clocks user_clock2] -to [get_ports {la_data_out[*] io_out[*]}]

# The accelerator's registers whose value is first used two cycles after it changes
# (nn_slow and the parameter latches in rtl/nn_accel.sv; simulated with NN_SLOW_CHECK).
foreach p {*u_accel.g_desc*u_r/*/Q *u_accel.g_dwc*/Q *u_accel.g_dwm*/Q *u_accel.u_dwq/*/Q *u_accel.g_par*u_l/Q} {
    set slow [get_pins -quiet $p]
    if { [llength $slow] } {
        set_multicycle_path -setup 2 -through $slow
        set_multicycle_path -hold 1 -through $slow
    }
}
