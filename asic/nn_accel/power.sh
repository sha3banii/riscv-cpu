#!/usr/bin/env bash
# Power of the laid-out accelerator, from its final netlist and extracted wires:
#   power.sh <run directory>          (STA=path to OpenSTA)
# Activity from the netlist (no delays, so no glitches) running keyword
# spotting under the RTL core (bench/kws_accel): 100 windows of 50 cycles over
# the inference ("busy"), and the wait for its start ("idle").
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; run=$1; o=build/power/post; mkdir -p $o
L=build/power/sky130_fd_sc_hd__tt_025C_1v80.lib; nl=$run/final/nl/nn_accel.nl.v
[ -f $o/imem.hex ] || { OUT=$o/bench bench/kws_accel/run.sh accel 1 > $o/bench.txt; cp $o/bench/*.hex $o/; }
cells=$(grep -oE '^ *sky130_fd_sc_hd__\w+' $nl | sort -u | tr -d ' ' | grep -v dlclkp | tr '\n' ' ')
# Cells without a function (fill, tap, decap, diodes) come out as empty modules.
"${YOSYS:-yowasp-yosys}" -q -p "read_liberty -ignore_miss_func $L; select -set u $cells; delete =* @u %d; write_verilog -noattr $o/cells.v" 2> /dev/null
sed 's/sky130_fd_sc_hd__dlclkp_2/sky130_fd_sc_hd__dlclkp_X/' asic/power/dlclkp_model.v > $o/gate.v
for s in 1 2 4; do sed "s/dlclkp_X/dlclkp_$s/" $o/gate.v; done > $o/gates.v
for c in $(grep -oE '^ *sky130_\w+' $nl | sort -u); do     # fill and taps: not in the liberty file
    grep -hq "^module $c *(" $o/cells.v $o/gates.v || echo "module $c; endmodule" >> $o/gates.v; done
rtl=$(ls rtl/*.sv | grep -v 'rtl/nn_accel\.sv')
printf '`verilator_config\ntracing_off -file "*/cells.v"\ntracing_off -file "*/gates.v"\ntracing_off -file "*CF_SRAM*"\n' > $o/t.vlt
verilator --cc --exe --build --timing --trace --trace-underscore -DPOWER_VCD -DNL -Wno-fatal -Wno-lint -Wno-style -O3 -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0" -j 4 \
    --Mdir $o/obj -GIMEM_HEX="\"$o/imem.hex\"" -GDMEM_HEX="\"$o/dmem.hex\"" -GVEC_HEX="\"$o/vectors.hex\"" -GACCEL=1 -GNVEC=1 -Irtl \
    $o/t.vlt "$here/power_main.cpp" $rtl $nl $o/cells.v $o/gates.v sim/models/CF_SRAM_1024x32.v bench/kws_accel/tb_kws_accel.sv --top-module tb_kws_accel > $o/ver.log 2>&1 \
    || { grep -m8 Error $o/ver.log; exit 2; }
$o/obj/Vtb_kws_accel $o/busy.vcd > $o/busy.log & $o/obj/Vtb_kws_accel $o/idle.vcd +idle > $o/idle.log & wait
grep -hE 'outputs wrong|vcd' $o/busy.log $o/idle.log
# One VCD time unit read as 1ns, whatever its header says.
for m in busy idle; do sed -i '1,30s/\$timescale.*/$timescale 1ns $end/' $o/$m.vcd; done
for m in busy idle; do
cat > $o/$m.tcl <<T
read_liberty $L
read_verilog $nl
link_design nn_accel
create_clock -name clk -period 10 [get_ports clk_i]
set_propagated_clock [all_clocks]
read_spef $run/final/spef/nom/nn_accel.nom.spef
read_vcd -scope TOP/tb_kws_accel/DUT/gen_dmem_sram/g_accel/u_accel_port/u_accel $o/$m.vcd
report_activity_annotation
report_power -digits 6
T
"${STA:-sta}" -no_splash -exit $o/$m.tcl > $o/$m.txt & done; wait
for m in busy idle; do echo "== $m (100MHz: 1mW = 10pJ per cycle)"; grep -A12 -E 'Annotated' $o/$m.txt; done
