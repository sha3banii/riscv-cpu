# asic_core_sram_top: the core clock (clk_i, from base.sdc at CLOCK_PERIOD)
# and the management read-back clock (mclk_i, Caravel's wb_clk_i, ~50MHz),
# asynchronous to each other. The read-back port's pins are timed against
# mclk_i; the loader pins against clk_i (the wrapper drives them from the
# core clock domain).
source $::env(SCRIPTS_DIR)/base.sdc
set_false_path -from [get_ports rst_ni]
create_clock -name mclk_i -period 20.0 [get_ports mclk_i]
set_clock_groups -asynchronous -group [get_clocks clk_i] -group [get_clocks mclk_i]
set_input_delay  4.0 -clock mclk_i [get_ports {m_en_i m_imem_i m_addr_i[*]}]
set_output_delay 4.0 -clock mclk_i [get_ports {m_rdata_o[*]}]
