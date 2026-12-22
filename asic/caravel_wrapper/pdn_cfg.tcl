# Power grid (FP_PDN_CFG). OpenLane's default multilayer grid with Caravel's
# ring, except for the SRAMs: CF_SRAM_1024x32 has its supply pins as met2
# strips across the macro and leaves met4 free, so the core's met4 straps run
# straight over it and drop onto every strip they cross. vccd1/vssd1 (the only
# supplies used) get a second pair of straps per pitch.
source $::env(SCRIPTS_DIR)/openroad/common/set_global_connections.tcl
set_global_connections
set secondary []
foreach vdd $::env(VDD_NETS) gnd $::env(GND_NETS) {
  foreach {net main type} [list $vdd $::env(VDD_NET) POWER $gnd $::env(GND_NET) GROUND] {
    if { $net == $main } continue
    lappend secondary $net
    if { [[ord::get_db_block] findNet $net] == "NULL" } {
      set n [odb::dbNet_create [ord::get_db_block] $net]
      $n setSpecial
      $n setSigType $type
    }
  }
}
set_voltage_domain -name CORE -power $::env(VDD_NET) -ground $::env(GND_NET) -secondary_power $secondary

define_pdn_grid -name stdcell_grid -starts_with POWER -voltage_domain CORE -pins "met4 met5"
add_pdn_stripe -grid stdcell_grid -layer met4 -width $::env(FP_PDN_VWIDTH) -pitch $::env(FP_PDN_VPITCH) \
  -offset $::env(FP_PDN_VOFFSET) -spacing $::env(FP_PDN_VSPACING) -starts_with POWER -extend_to_core_ring
# Second vccd1/vssd1 pair, in the gap the eight nets leave.
add_pdn_stripe -grid stdcell_grid -layer met4 -width $::env(FP_PDN_VWIDTH) -pitch $::env(FP_PDN_VPITCH) \
  -offset [expr $::env(FP_PDN_VOFFSET) + 100.0] -spacing $::env(FP_PDN_VSPACING) \
  -nets "$::env(VDD_NET) $::env(GND_NET)" -starts_with POWER -extend_to_core_ring
add_pdn_stripe -grid stdcell_grid -layer met5 -width $::env(FP_PDN_HWIDTH) -pitch $::env(FP_PDN_HPITCH) \
  -offset $::env(FP_PDN_HOFFSET) -spacing $::env(FP_PDN_HSPACING) -starts_with POWER -extend_to_core_ring
add_pdn_connect -grid stdcell_grid -layers "met4 met5"
add_pdn_stripe -grid stdcell_grid -layer met1 -width $::env(FP_PDN_RAIL_WIDTH) -followpins -starts_with POWER
add_pdn_connect -grid stdcell_grid -layers "met1 met4"
add_pdn_ring -grid stdcell_grid -layers "met4 met5" \
  -widths "$::env(FP_PDN_CORE_RING_VWIDTH) $::env(FP_PDN_CORE_RING_HWIDTH)" \
  -spacings "$::env(FP_PDN_CORE_RING_VSPACING) $::env(FP_PDN_CORE_RING_HSPACING)" \
  -core_offset "$::env(FP_PDN_CORE_RING_VOFFSET) $::env(FP_PDN_CORE_RING_HOFFSET)"

define_pdn_grid -macro -default -name macro -starts_with POWER -grid_over_pg_pins \
  -halo "$::env(FP_PDN_HORIZONTAL_HALO) $::env(FP_PDN_VERTICAL_HALO)"
add_pdn_connect -grid macro -layers "met2 met4"
