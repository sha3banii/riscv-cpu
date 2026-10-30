# Timing constraints for asic_core_pipelined_top: OpenLane's default SDC
# plus the one exception this design needs.
source $::env(SCRIPTS_DIR)/base.sdc

# rst_ni is an asynchronous reset pad. It is only ever consumed by
# rst_sync.sv's two-flop synchronizer, which exists precisely so that
# rst_ni's assertion and deassertion need no timing relationship to
# clk_i (the second flop absorbs metastability; the core sees a reset
# that deasserts synchronously). Timing rst_ni as a clocked input
# reported a recovery/removal "violation" (-0.173ns hold at
# ss_100C_1v60, 2026-10-30) that cannot occur functionally.
set_false_path -from [get_ports rst_ni]
