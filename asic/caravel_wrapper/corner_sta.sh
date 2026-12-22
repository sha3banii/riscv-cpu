#!/usr/bin/env bash
# Per-corner timing of a routed wrapper run, with the SRAM's SPICE liberty for
# each corner (OpenLane's in-flow STA has one SRAM liberty for all corners).
# The core clock is re-created at each period; Wishbone stays at 25ns.
# Fmax of a corner: the smaller of where core setup turns positive and the
# SRAM's own minimum period (TT 5.752 / SS 15.0 / FF 3.54ns), which OpenSTA
# does not check.
#
# Usage: ./corner_sta.sh <run dir>     writes <run dir>/corner_sta/{tt,ss,ff}.rpt
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; run="$(cd "$1" && pwd)"; out="$run/corner_sta"; mkdir -p "$out"
top=user_project_wrapper
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)
sram="$here/../sram2k/macro/sky130_sram_2kbyte_1rw1r_32x512_8"
fill=$(ls -d "$run"/*-openroad-fillinsertion | tail -1); rcx=$(ls -d "$run"/*-openroad-rcx | tail -1)
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
# The signoff constraints (not the layout ones, which carry extra hold margin),
# with the design's slew/cap/fanout targets removed: the libraries' own limits.
sed -E -e '/set_max_(transition|capacitance|fanout)/d' -e 's/\$::env\(CLOCK_PERIOD\)/6/; s/\$::env\(CLOCK_UNCERTAINTY_CONSTRAINT\)/0.25/; s/\$::env\(CLOCK_TRANSITION_CONSTRAINT\)/0.15/; s/\[expr \$::env\(OUTPUT_CAP_LOAD\) \/ 1000.0\]/0.033442/' \
  "$here/user_project_wrapper.sdc" > "$out/signoff.sdc"
corner() { # name stdlib sramlib rc periods
cat > "$out/$1.tcl" <<TCL
read_liberty $pdk/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__$2.lib
read_liberty ${sram}_$3.spice.lib
read_verilog $fill/$top.pnl.v
link_design $top
read_spef $rcx/$4/$top.$4.spef
read_sdc $out/signoff.sdc
foreach p {$5} {
  create_clock -name user_clock2 -period \$p [get_ports user_clock2]
  set_clock_uncertainty 0.25 [get_clocks user_clock2]
  set_propagated_clock [all_clocks]
  # Re-creating the clock drops the exceptions that named it.
  set_clock_groups -asynchronous -group {user_clock2} -group {wb_clk_i}
  set_false_path -from [get_clocks user_clock2] -to [get_ports {la_data_out[*] io_out[*]}]
  puts "=== $1 core period \$p"
  foreach d {max min} {
    puts "-- \$d"
    report_checks -path_delay \$d -format end -group_count 3 -endpoint_count 1 -digits 3
  }
}
puts "=== worst core path"
report_checks -path_delay max -to [get_clocks user_clock2] -fields {slew cap fanout} -digits 3
puts "=== worst wishbone path"
report_checks -path_delay max -to [get_clocks wb_clk_i] -fields {slew cap fanout} -digits 3
puts "=== library limits (slew, cap)"
report_check_types -max_slew -max_capacitance -violators
exit
TCL
(cd ~/tools/openlane2 && nix-shell --run "sta -no_init -exit $out/$1.tcl") > "$out/$1.rpt" 2>&1; }
corner tt tt_025C_1v80 TT_1p8V_25C nom "7 5.752" &
corner ss ss_100C_1v60 SS_1p6V_100C max "15.0" &
corner ff ff_n40C_1v95 FF_1p95V_n40C min "5.752" &
wait
for c in tt ss ff; do awk '/^=== worst/{exit} /^===|^--|MET|VIOLATED|^max_delay|^min_delay|rror/' "$out/$c.rpt"
  l=$(sed -n '/=== library limits/,$p' "$out/$c.rpt" | grep VIOLATED || true)
  echo "$c over library limits: $(grep -vc u_macro <<< "$l" || true) standard-cell pins, $(grep -c u_macro <<< "$l" || true) SRAM pins"
  grep -v u_macro <<< "$l" | head -8 || true
done
