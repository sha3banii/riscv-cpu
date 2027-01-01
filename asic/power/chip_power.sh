#!/usr/bin/env bash
# Power of the laid-out user area running keyword spotting, from its final
# netlist and extracted wires:   [CYCLES=82600] chip_power.sh <run dir>    (STA=path to OpenSTA)
# As sim.sh and power.sh: one inference (CYCLES, a little over its length), 50 windows of 100 cycles traced, SRAM
# accesses counted. Printed twice: without delays, then with them, so with glitches (the figure to quote). Needs sim.sh accel's program.
# MODE=accel64 or vww64: the 64KB design, with sim.sh's program of that name (vww64: one image of visual wake words).
# IDLE=1: instead of an inference, two ways of having nothing to do (sim_idle.cpp): the core stopped by the
# firmware, and spinning in a loop. Prints mW at 10ns per cycle; needs no program.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; run=$1; o=build/power; w=$o/chip; [ -z "${IDLE:-}" ] || w=$o/chip_idle; mkdir -p $w
L=$o/sky130_fd_sc_hd__tt_025C_1v80.lib; top=user_project_wrapper
nl=$(ls $run/*-openroad-fillinsertion/$top.nl.v | tail -1); spef=$(ls $run/*-openroad-rcx/nom/$top.nom.spef | tail -1)
python3 - $nl $w/sim.v <<'P'
import re, sys      # without fill, taps and diodes: nothing to simulate
s = open(sys.argv[1]).read()
drop = re.compile(r'\s*sky130_(?:ef_\w+|\w+?__(?:fill|tap|decap|diode|tapvpwrvgnd|fakediode)\w*)\s')
s = ''.join(x for x in re.split(r'(?<=;)', s) if not drop.match(x))
open(sys.argv[2], 'w').write(s)
P
cells=$(grep -oE '^ *sky130_fd_sc_hd__\w+' $w/sim.v | sort -u | tr -d ' ' | grep -v dlclkp | tr '\n' ' ')
"${YOSYS:-yowasp-yosys}" -q -p "read_liberty -ignore_miss_func $L; select -set u $cells; delete =* @u %d; write_verilog -noattr $w/cells.v" 2> /dev/null
# Latches change when their clock falls, as in sim.sh. Without this a visual wake words layer read a new value a cycle early.
sed -i -E '/^  always @\*$/{N;s/always @\*\n    if \((.*)\) (\S+) = /always @(negedge \1)\n    \2 <= /}' $w/cells.v
: > $w/gates.v; for s in 1 2 4; do sed "s/dlclkp_2/dlclkp_$s/" asic/power/dlclkp_model.v >> $w/gates.v; done
cat > $w/shim.v <<'V'
module riscv_soc (input wb_clk_i, wb_rst_i, wbs_stb_i, wbs_cyc_i, wbs_we_i, input [3:0] wbs_sel_i, input [31:0] wbs_adr_i, wbs_dat_i,
    output wbs_ack_o, output [31:0] wbs_dat_o, input core_clk_i, output [127:0] la_data_out, output done_o);
  wire [37:0] io_out; assign done_o = io_out[16];
  user_project_wrapper u (.wb_clk_i(wb_clk_i), .wb_rst_i(wb_rst_i), .wbs_stb_i(wbs_stb_i), .wbs_cyc_i(wbs_cyc_i), .wbs_we_i(wbs_we_i),
    .wbs_sel_i(wbs_sel_i), .wbs_adr_i(wbs_adr_i), .wbs_dat_i(wbs_dat_i), .wbs_ack_o(wbs_ack_o), .wbs_dat_o(wbs_dat_o),
    .la_data_in(128'b0), .la_oenb(128'b0), .la_data_out(la_data_out), .io_in(38'b0), .io_out(io_out), .user_clock2(core_clk_i));
endmodule
V
printf '`verilator_config\ntracing_off -file "*/cells.v"\ntracing_off -file "*/gates.v"\ntracing_off -file "*/sram_count.v"\n' > $w/t.vlt
verilator --cc --exe --build -j ${JOBS:-2} --trace --trace-underscore -O3 -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0" -Wno-fatal -Wno-lint -Wno-style --top-module riscv_soc \
    --Mdir $w/obj $w/t.vlt $w/shim.v $w/sim.v $w/cells.v $w/gates.v "$here/sram_count.v" "$here/$([ -n "${IDLE:-}" ] && echo sim_idle || echo sim_gates).cpp" > $w/ver.log 2>&1 || { grep -A3 -i error $w/ver.log | head -20; exit 2; }
tcl() { cat <<T
read_liberty $L
read_liberty $o/CF_SRAM_1024x32_tt_180V_25C.lib
read_verilog $nl
link_design $top
create_clock -name core -period 10 [get_ports user_clock2]
create_clock -name wb -period 40 [get_ports wb_clk_i]
set_clock_groups -asynchronous -group core -group wb
set_propagated_clock [all_clocks]
read_spef $spef
read_vcd -scope TOP/riscv_soc/u $1
report_activity_annotation
report_power -digits 6
T
}
if [ -n "${IDLE:-}" ]; then
    for m in stop spin; do (
        $w/obj/Vriscv_soc $m $w/$m.vcd 400 > $w/$m.txt
        sed -i '1,30s/\$timescale.*/$timescale 1ns $end/' $w/$m.vcd
        tcl $w/$m.vcd > $w/$m.tcl; "${STA:-sta}" -no_splash -exit $w/$m.tcl > $w/power_$m.txt 2>&1; rm $w/$m.vcd ) & done; wait
    for m in stop spin; do cat $w/$m.txt; sed -n '/^Group/,/^Total/p' $w/power_$m.txt; done
    exit
fi
mode=${MODE:-accel}; m=$o/$mode; c=chip; [ $mode = accel ] || c=chip_$mode; cg=${c/chip/chip_glitch}; extra=(); pc=0
if [ $mode = vww64 ]; then extra=($m/x.hex $m/want.hex); else pc=$(riscv64-unknown-elf-nm $m/kws.elf | awk '$3=="infer_entry"{print $1}'); fi
$w/obj/Vriscv_soc $m/i.hex $m/d.hex "$pc" ${CYCLES:-82600} $o/$c.vcd ${WINDOWS:-50} 100 "${extra[@]}" | tee $o/$c.txt
sed -i '1,30s/\$timescale.*/$timescale 1ns $end/' $o/$c.vcd
tcl $o/$c.vcd > $w/p.tcl
"${STA:-sta}" -no_splash -exit $w/p.tcl > $o/power_$c.txt 2>&1
grep -A2 Annotated $o/power_$c.txt
python3 asic/power/energy.py $c
# The same with every gate's and wire's delay, so with glitches (glitch_sim.cpp).
sed '/^read_vcd/,$d' $w/p.tcl > $w/sdf.tcl; echo "write_sdf -digits 4 -no_timestamp $w/chip.sdf" >> $w/sdf.tcl
"${STA:-sta}" -no_splash -exit $w/sdf.tcl > $w/sdf.log 2>&1
python3 asic/power/glitch_prep.py $w/sim.v $w/chip.sdf $L $o/$c.vcd TOP/riscv_soc/u $w/chip.prep
g++ -O3 -std=c++17 -pthread -o $w/glitch_sim asic/power/glitch_sim.cpp
$w/glitch_sim $w/chip.prep $o/$c.vcd 100 $w/chip
sed '/^read_vcd/,$d' $w/p.tcl > $w/g.tcl; printf 'read_saif -scope user_project_wrapper %s\nreport_activity_annotation\nreport_power -digits 6\n' $w/chip.saif >> $w/g.tcl
"${STA:-sta}" -no_splash -exit $w/g.tcl > $o/power_$cg.txt 2>&1; cp $o/$c.txt $o/$cg.txt
python3 asic/power/energy.py $cg
