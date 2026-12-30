#!/usr/bin/env bash
# Supply drop of a routed layout, fed at four points on the edge ring (one per side).
# OpenLane's own report assumes the supply comes in all over the top metal and shows far too little.
#   PDK_ROOT=<dir with sky130A> supply_drop.sh <run dir>      ACTIVITY=0.1  toggles per cycle, at 80MHz
# The activity is an assumption: compare the total power it prints with chip_power.sh's.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; odb=$(ls "$(realpath "$1")"/*fillinsertion/user_project_wrapper.odb | tail -1)
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
cat > "$w/ir.tcl" <<T
read_db /r.odb
read_liberty /pdk/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib
read_liberty /work/asic/cf_sram/vendor/lib/CF_SRAM_1024x32_tt_180V_25C.lib
create_clock -name c -period 12.5 [get_ports user_clock2]
create_clock -name w -period 25 [get_ports wb_clk_i]
set_propagated_clock [all_clocks]
set_power_activity -global -activity ${ACTIVITY:-0.1} -duty 0.5
report_power
foreach {n v pts} {vccd1 1.8 {{-8.5 1760} {2928 1760} {1460 -3} {1460 3522.8}} vssd1 0 {{-13.3 1760} {2933 1760} {1460 -8} {1460 3527.6}}} {
  set f [open /tmp/\$n.v w]; foreach p \$pts { puts \$f "[lindex \$p 0],[lindex \$p 1],3,\$v" }; close \$f
  set_pdnsim_net_voltage -net \$n -voltage \$v
  analyze_power_grid -net \$n -vsrc /tmp/\$n.v
}
exit
T
docker run --rm -v "$odb":/r.odb:ro -v "$root":/work:ro -v "$PDK_ROOT":/pdk:ro -v "$w":/w "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" \
    openroad -exit -no_splash /w/ir.tcl > "$w/log" 2>&1 || { tail -5 "$w/log"; exit 1; }
grep -E '^(Net|Total|Worst|Average|Percentage)|ERR' "$w/log"
