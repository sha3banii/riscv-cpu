#!/usr/bin/env bash
# Idle power of the synthesized chip design (synth.sh, buffer.sh, then sim.sh accel once for its cell models): the core stopped by the
# firmware, and spinning in a loop (sim_idle.cpp). mW at 100MHz. After layout: IDLE=1 chip_power.sh.   (STA=path to OpenSTA)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; o=build/power; w=$o/idle; mkdir -p $w
for s in 2 4; do sed "s/dlclkp_2/dlclkp_$s/" asic/power/dlclkp_model.v; done > $w/dlclkp.v
if [ ! -x $w/obj/Vriscv_soc ] || [ $o/soc1.v -nt $w/obj/Vriscv_soc ]; then
    verilator --cc --exe --build -j ${JOBS:-3} --trace --trace-underscore --trace-depth 2 -O3 -MAKEFLAGS "OPT_FAST=-O0 OPT_SLOW=-O0" -Wno-fatal -Wno-lint -Wno-style \
        --top-module riscv_soc --Mdir $w/obj $o/soc1.v $o/cells1.v asic/power/sram_count.v $w/dlclkp.v "$here/sim_idle.cpp" > $w/ver.log 2>&1 || { grep -A3 -i error $w/ver.log | head; exit 2; }
fi
for m in stop spin; do (
    $w/obj/Vriscv_soc $m $w/$m.vcd 400 > $w/$m.txt; sed -i '1,30s/\$timescale.*/$timescale 1ns $end/' $w/$m.vcd
    A=1 VCD=$w/$m.vcd SCOPE=TOP/riscv_soc "${STA:-sta}" -no_splash -exit asic/power/power.tcl > $w/power_$m.txt 2>&1; rm $w/$m.vcd ) & done; wait
for m in stop spin; do cat $w/$m.txt; sed -n '/^Sequential/,/^Total/p' $w/power_$m.txt | cut -c1-76; done
