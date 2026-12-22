# asic_core_sram_top: one clock, clk_i (base.sdc, CLOCK_PERIOD). The
# loader pins are driven from the core clock domain by the wrapper.
source $::env(SCRIPTS_DIR)/base.sdc
set_false_path -from [get_ports rst_ni]
# The loader's input pins end in the stand-in's registers, which are inside
# riscv_soc on the chip: not chip I/O, so no hold repair for them.
set_false_path -hold -from [get_ports ld_*]
