#!/usr/bin/env bash
# Power of finished runs (sim.sh) and energy per inference:  power.sh accel cpu cpu_tuned
# Needs OpenSTA (STA=path to sta) and buffer.sh's netlists.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; o=build/power
for m in "$@"; do (
  a=0; [ "$m" = accel ] && a=1
  # One VCD time unit read as 1ns, whatever its header says
  sed '1,30s/\$timescale.*/$timescale 1ns $end/' $o/$m.vcd > $o/${m}_ns.vcd
  A=$a VCD=$o/${m}_ns.vcd SCOPE=TOP/riscv_soc "${STA:-sta}" -no_splash -exit asic/power/power.tcl > $o/power_$m.txt ) & done; wait
grep -H -A2 'Annotated' $(for m in "$@"; do echo $o/power_$m.txt; done)
python3 asic/power/energy.py "$@"
