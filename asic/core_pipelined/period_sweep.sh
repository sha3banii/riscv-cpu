#!/usr/bin/env bash
# Per-corner clock-period sweep of a finished run, with the SRAM macro's
# SPICE-characterized liberty for each corner (asic/dmem_sram/char).
#
# OpenLane's in-flow STA can only give the SRAM one liberty for every
# corner (EXTRA_LIBS), so its per-corner slacks are not the real ones.
# This re-times the routed netlist with extracted parasitics at TT/SS/FF,
# re-creating the clock at each period, and prints setup/hold worst slack
# and the worst setup endpoint. A corner's Fmax is the smaller of where
# setup turns positive here and the SRAM's own minimum_period, which
# OpenSTA does not check (TT 5.605 / SS 14.375 / FF 3.491ns).
#
# Usage: ./period_sweep.sh <run dir> ["periods"]
#   SRAM=<liberty path prefix> (default: the 1KB macro), TOP=<top module>
#   FINAL_DIR=<dir> overrides <run dir>/final (pnl/, sdc/, spef/{nom,min,max}/)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
run="$(cd "$1" && pwd)"
fin="${FINAL_DIR:-$run/final}"
periods="${2:-4.5 5 5.5 6 7 8 10 11 12 13 14 15}"
out="$run/period_sweep"
mkdir -p "$out"
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)
lib="$pdk/libs.ref/sky130_fd_sc_hd/lib"
sram="${SRAM:-$here/../dmem_sram/macro/sky130_sram_1kbyte_1rw1r_32x256_8}"
top="${TOP:-asic_core_pipelined_top}"

cat > "$out/sweep.tcl" <<'EOF'
read_liberty $::env(STDLIB)
read_liberty $::env(SRAMLIB)
read_verilog [glob $::env(FIN)/pnl/*.pnl.v]
link_design $::env(TOP)
read_spef [glob $::env(FIN)/spef/$::env(RC)/*.spef]
read_sdc [glob $::env(FIN)/sdc/*.sdc]
foreach p $::env(PERIODS) {
  create_clock -name clk_i -period $p [get_ports clk_i]
  set_clock_uncertainty 0.25 [get_clocks clk_i]
  set_propagated_clock [all_clocks]
  with_output_to_variable s { report_worst_slack -max -digits 3 }
  with_output_to_variable h { report_worst_slack -min -digits 3 }
  with_output_to_variable e { report_checks -path_delay max -format end -digits 3 }
  set ep [lindex [regexp -all -inline {\n(\S+/\S+) \(} $e] 1]
  puts [format "period %-5s setup %8s  hold %7s  worst setup endpoint %s" $p [lindex $s end] [lindex $h end] $ep]
}
exit
EOF

. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
for c in "tt tt_025C_1v80 TT_1p8V_25C nom" "ss ss_100C_1v60 SS_1p6V_100C max" "ff ff_n40C_1v95 FF_1p95V_n40C min"; do
  set -- $c
  echo "== $1"
  (cd ~/tools/openlane2 && STDLIB="$lib/sky130_fd_sc_hd__$2.lib" SRAMLIB="${sram}_$3.spice.lib" \
     TOP="$top" FIN="$fin" RC="$4" PERIODS="$periods" nix-shell --run "sta -no_init -exit $out/sweep.tcl" 2>&1) \
    | grep -E "^period|rror" | tee "$out/$1.txt"
done
