#!/usr/bin/env bash
# signoff_sta.sh <run dir> <out dir>: setup, hold, slew and load of a routed run,
# in every corner, on the extracted wires.
# Uses a current OpenSTA (STA=, 3.x), not the 2.6 inside OpenLane 2.3.10: 2.6 can't
# match extracted names of cells below a kept hierarchy (g_buf\[5\].u_mq/_71_), prints
# "net ... not found", and times those nets without their wire. Fails if any driven net has no wire.
# PDK_ROOT= as for run_accel.sh; ECO="cell=master ..." also times those swaps.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
run=$(realpath "$1"); mkdir -p "$2"; out=$(realpath "$2")
sta=${STA:?path to OpenSTA 3.x}
export TIME_DERATING_CONSTRAINT=${TIME_DERATING_CONSTRAINT:-5} CLOCK_PERIOD=${CLOCK_PERIOD:-12.5}
export CLOCK_UNCERTAINTY_CONSTRAINT=0.25 CLOCK_TRANSITION_CONSTRAINT=0.15 MAX_FANOUT_CONSTRAINT=1000
export MAX_TRANSITION_CONSTRAINT=1.5 OUTPUT_CAP_LOAD=33.442
export MAX_CAPACITANCE_CONSTRAINT=10  # the library's own limit per cell is lower and applies
export SDC="$root/asic/caravel_wrapper/user_project_wrapper.sdc"
NETLIST=$(ls "$run"/*fillinsertion/user_project_wrapper.nl.v); export NETLIST
lib="$PDK_ROOT/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__" ram="$root/asic/cf_sram/vendor/lib/CF_SRAM_1024x32_"
one() { # cells sram wires
    LIBS="$lib$1.lib $ram$2.lib" SPEF=$(ls "$run"/*rcx/"$3"/*.spef) "$sta" -no_splash -exit "$root/asic/flow/signoff_sta.tcl" > "$out/$1.txt" 2>&1
}
one ss_n40C_1v60 ss_160V_n40C max & a=$!; one ss_100C_1v60 ss_160V_100C max & b=$!
wait $a; wait $b
one ff_n40C_1v95 ff_195V_n40C min & a=$!; one tt_025C_1v80 tt_180V_25C nom & b=$!
wait $a; wait $b
python3 -I "$root/asic/flow/signoff_sta.py" "$out" "$CLOCK_PERIOD"
