#!/usr/bin/env bash
# Electrical signoff against the standard-cell library's own limits.
#
# OpenLane's checkers judge slew/cap/fanout against its design targets
# (MAX_TRANSITION_CONSTRAINT 0.75ns, MAX_CAPACITANCE_CONSTRAINT 0.2pF,
# MAX_FANOUT_CONSTRAINT 10), which are deliberate margins below the
# sky130_fd_sc_hd characterized limits (default_max_transition 1.5ns, and
# per-pin max_capacitance). This re-runs OpenSTA on a finished run's
# routed netlist and extracted parasitics with those design targets
# removed from the SDC, so only the libraries' limits apply, at all three
# corners. The SRAM macro uses its SPICE-characterized liberty for each
# corner (asic/dmem_sram/char, 2026-11-19), not the flow-only .flow.lib,
# so its table-edge pin limits stay visible.
#
# Usage: ./lib_limits_sta.sh <run dir>    e.g. runs/sweep_hdi
#   SRAM=<liberty path prefix> (default: the 1KB macro), TOP=<top module>,
#   FINAL_DIR=<dir> overrides <run dir>/final
# Writes <run dir>/lib_limits/{tt,ss,ff}.rpt and prints a summary.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
run="$(cd "$1" && pwd)"
fin="${FINAL_DIR:-$run/final}"
out="$run/lib_limits"
mkdir -p "$out"
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)
lib="$pdk/libs.ref/sky130_fd_sc_hd/lib"
sram="${SRAM:-$here/../dmem_sram/macro/sky130_sram_1kbyte_1rw1r_32x256_8}"
top="${TOP:-asic_core_pipelined_top}"

grep -vE "set_max_(transition|capacitance|fanout)" "$fin"/sdc/*.sdc > "$out/libonly.sdc"

cat > "$out/sta.tcl" <<EOF
define_corners tt ss ff
foreach {corner l m} {tt tt_025C_1v80 TT_1p8V_25C ss ss_100C_1v60 SS_1p6V_100C ff ff_n40C_1v95 FF_1p95V_n40C} {
  read_liberty -corner \$corner $lib/sky130_fd_sc_hd__\$l.lib
  read_liberty -corner \$corner ${sram}_\$m.spice.lib
}
read_verilog [glob $fin/pnl/*.pnl.v]
link_design $top
read_spef -corner tt [glob $fin/spef/nom/*.spef]
read_spef -corner ss [glob $fin/spef/max/*.spef]
read_spef -corner ff [glob $fin/spef/min/*.spef]
read_sdc $out/libonly.sdc
foreach c {tt ss ff} {
  report_check_types -max_slew -max_capacitance -max_fanout -violators -corner \$c > $out/\$c.rpt
}
exit
EOF

. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
(cd ~/tools/openlane2 && nix-shell --run "sta -no_init -exit $out/sta.tcl" > "$out/sta.log" 2>&1)

for c in tt ss ff; do
  for sec in "max slew" "max capacitance" "max fanout"; do
    v=$(awk -v s="$sec" '$0==s{f=1;next} /^max (slew|capacitance|fanout)$/{f=0} f && /VIOLATED/' "$out/$c.rpt")
    n=$(printf '%s' "$v" | grep -c . || true)
    m=$(printf '%s' "$v" | grep -cE "u_dmem_macro|u_macro" || true)
    printf '%s %-16s %4d violations (%d on SRAM macro pins, %d on standard cells)\n' "$c" "$sec:" "$n" "$m" "$((n - m))"
  done
done
