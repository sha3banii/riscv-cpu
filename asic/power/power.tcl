# Power of soc{0,1}b.v with activity from a sampled VCD.  env: A (0|1), VCD
# The VCD's clock cycle is 10 time units, read as 10ns, so 1mW here = 10pJ per cycle.
read_liberty build/power/sky130_fd_sc_hd__tt_025C_1v80.lib
read_liberty build/power/CF_SRAM_1024x32_tt_180V_25C.lib
read_verilog build/power/soc$::env(A)b.v
link_design riscv_soc
create_clock -name core -period 10 [get_ports core_clk_i]
create_clock -name wb -period 40 [get_ports wb_clk_i]
set_clock_groups -asynchronous -group core -group wb
set_propagated_clock [all_clocks]
set_wire_load_model -name Small
read_vcd -scope $::env(SCOPE) $::env(VCD)
report_activity_annotation
report_power -digits 6
exit
