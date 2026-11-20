# Characterize the published sky130_sram_1kbyte_1rw1r_32x256_8 macro (its
# own SPICE netlist) at one PVT corner matching our OpenLane STA corners.
word_size = 32
num_words = 256
write_size = 8
num_rw_ports = 1
num_r_ports = 1
num_w_ports = 0
tech_name = "sky130"
process_corners = ["SS"]
supply_voltages = [1.6]
temperatures = [100]
nominal_corner_only = False
analytical_delay = False
use_pex = False
netlist_only = True
check_lvsdrc = False
output_name = "sky130_sram_1kbyte_1rw1r_32x256_8"
output_path = "out_SS_1p6V_100C"
# ngspice comes from run_char.sh's nix-shell; do not re-wrap in nix develop
use_nix = False
# Exactly this one PVT corner (process_corners/supply_voltages/temperatures
# alone also add OpenRAM's default temperature/supply/process sweep)
use_specified_corners = [("SS", 1.6, 100)]
# Macro size from its LEF (um), for the .lib area field
macro_width = 479.78
macro_height = 397.5
