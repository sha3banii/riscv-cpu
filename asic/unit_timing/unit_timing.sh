#!/usr/bin/env bash
# Quick standalone timing of an RTL unit on sky130_fd_sc_hd: Yosys synthesis
# (ABC with a delay target) + OpenSTA at TT and SS, no placement or wires.
# An early estimate of logic depth only; the real numbers come from the
# full OpenLane run and period_sweep.sh.
#
# Usage: ./unit_timing.sh <top> <period_ns> <rtl files...>
set -euo pipefail
top=$1; period=$2; shift 2
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/out_$top"; mkdir -p "$out"
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)
lib="$pdk/libs.ref/sky130_fd_sc_hd/lib"
srcs=""; for f in "$@"; do srcs="$srcs $(cd "$(dirname "$f")" && pwd)/$(basename "$f")"; done
cat > "$out/synth.ys" <<YS
read_verilog -sv $srcs
synth -flatten -top $top
dfflibmap -liberty $lib/sky130_fd_sc_hd__tt_025C_1v80.lib
abc -D $(python3 -c "print(int($period*1000))") -liberty $lib/sky130_fd_sc_hd__tt_025C_1v80.lib
opt_clean -purge
stat -liberty $lib/sky130_fd_sc_hd__tt_025C_1v80.lib
write_verilog -noattr $out/netlist.v
YS
cat > "$out/sta.tcl" <<TCL
foreach {c l} {TT tt_025C_1v80 SS ss_100C_1v60} {
  read_liberty $lib/sky130_fd_sc_hd__\$l.lib
  read_verilog $out/netlist.v
  link_design $top
  create_clock -name clk -period $period [get_ports clk_i]
  set_input_delay 0 -clock clk [delete_from_list [all_inputs] [get_ports clk_i]]
  set_output_delay 0 -clock clk [all_outputs]
  puts "== \$c"
  # Worst reg-to-reg path ending at each register group named in
  # ENDPOINTS (space-separated glob patterns on flop instance names), or
  # overall if none given.
  foreach pat {${ENDPOINTS:-*}} {
    set d [get_pins -quiet -of_objects [get_cells -quiet \$pat] -filter "direction==input && name==D"]
    if {[llength \$d] == 0} { puts "  (no flops match \$pat)"; continue }
    with_output_to_variable r { report_checks -path_delay max -from [all_registers -clock_pins] -to \$d -format end -digits 3 }
    set slack [lindex [regexp -all -inline {\(\S+\)} \$r] 0]
    puts [format "  %-28s %s" \$pat [lindex [split [string trim \$r] "\n"] end]]
  }
}
exit
TCL
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
cd ~/tools/openlane2
rm -f "$out/netlist.v"
nix-shell --run "yosys -q -s $out/synth.ys -l $out/synth.log >/dev/null || { echo SYNTHESIS FAILED; grep ERROR $out/synth.log; exit 1; }; grep -E 'Chip area|cells$' $out/synth.log | tail -2; sta -no_init -exit $out/sta.tcl" 2>&1 | grep -vE "^Warning|unpacking|derivation|^\s*$|OpenSTA|License|free software|warranty|copying"
