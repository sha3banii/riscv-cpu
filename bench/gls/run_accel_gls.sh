#!/usr/bin/env bash
# Gate-level simulation of the laid-out user area with the accelerator: its
# final netlist runs bench/kws_accel's program over Wishbone (4 inferences,
# after an aborted one) from random power-up states. Zero-delay, so function
# only; timing is STA's job.
#   LIB=<tt liberty> run_accel_gls.sh <run dir>     SEEDS="1 2 3"
#   NETLIST=<file>: that netlist instead of the final one. Do it right after synthesis: it
#     found OpenLane's Yosys 0.46 reading ~W'(x) as W'(x), which left a third of the data
#     memory's banks unselected (2026-12-27). Keep the run directory outside /tmp (yowasp-yosys).
# The program must fit the netlist: for the layout y3 (2026-12-28) run it from commit 9583721, as
# the descriptors changed after it (docs/nn_accel.md).
#   VWW=<vww_96_int8.tflite>: also visual wake words, one image (IMAGES, PYTHON as bench/vww/run.sh); needs the 64KB design.
#   GLS_MUTANT=<0..1>: one xor2, at that fraction of the netlist, made an or2.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"; run="$(cd "$1" && pwd)"
w="$run/gls${GLS_MUTANT:+_mutant_$GLS_MUTANT}"; mkdir -p "$w"
[ -n "${NETLIST:-}" ] || NETLIST="$(ls "$run"/*-openroad-fillinsertion/user_project_wrapper.nl.v | tail -1)"
cp "$NETLIST" "$w/final.v"
python3 - "$w/final.v" "${GLS_MUTANT:-}" <<'P'
import re, sys
s = open(sys.argv[1]).read()
if sys.argv[2]:
    h = [m for m in re.finditer(r"sky130_fd_sc_hd__xor2_\d+ ", s)]; m = h[int(len(h) * float(sys.argv[2]))]
    print("altered:", s[m.start():m.end() + 12].split("(")[0]); s = s[:m.start()] + "sky130_fd_sc_hd__or2_1 " + s[m.end():]
open(sys.argv[1], "w").write(s)
P
: > "$w/gates.v"
for s in 1 2 4; do sed "s/dlclkp_2/dlclkp_$s/" "$repo/asic/power/dlclkp_model.v" >> "$w/gates.v"; done
cat > "$w/conv.ys" <<Y
read_liberty -ignore_miss_func -overwrite $LIB
delete sky130_fd_sc_hd__dlclkp_1 sky130_fd_sc_hd__dlclkp_2 sky130_fd_sc_hd__dlclkp_4
read_verilog $w/gates.v $repo/asic/cf_sram/CF_SRAM_1024x32_blackbox.v $w/final.v
hierarchy -top user_project_wrapper
delete t:sky130_fd_sc_hd__diode_2 t:sky130_*__decap* t:sky130_*__fill* t:sky130_*__tap* t:sky130_ef*
proc
flatten
opt_clean
delete CF_SRAM_1024x32
write_verilog -noattr $w/gate.v
Y
"${YOSYS:-yowasp-yosys}" -q -s "$w/conv.ys" > "$w/conv.log" 2>&1 || { tail -5 "$w/conv.log"; exit 1; }
# Latches change when their clock falls, see asic/power/sim.sh. Otherwise a short swapped layer reads the new value a cycle early.
sed -i -E '/^  always @\*$/{N;s/always @\*\n    if \(([^!].*)\) (\S+) += /always @(negedge \1)\n    \2 <= /}' "$w/gate.v"
# All of them (a name can end in a space), and not the clock gates' own latches: those are open while the clock is low.
! grep -A1 '^  always @\*$' "$w/gate.v" | grep -q '^    if ([^!]' || { echo "not every latch was changed"; exit 1; }
echo "unmapped sky130 cells left: $(grep -cE '^ *sky130_' "$w/gate.v" || true), SRAMs: $(grep -cE '^ *CF_SRAM_1024x32 ' "$w/gate.v")"
OUT="$w/kws" "$repo/bench/kws_accel/run.sh" soc > "$w/rtl.log" 2>&1 || { tail -5 "$w/rtl.log"; exit 1; }
echo "RTL:    $(grep -E 'inferences' "$w/rtl.log")"
verilator --binary --timing -O3 -DGLS -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD --x-initial unique --Mdir "$w/obj" \
    -GIMEM_HEX="\"$w/kws/imem.hex\"" -GDMEM_HEX="\"$w/kws/dmem.hex\"" -GIWORDS="$(wc -l < "$w/kws/imem.hex")" -GDWORDS="$(wc -l < "$w/kws/dmem.hex")" \
    "$w/gate.v" "$repo/sim/models/CF_SRAM_1024x32.v" "$repo/bench/kws_accel/tb_kws_soc.sv" --top-module tb_kws_soc -j "${GLS_JOBS:-4}" > "$w/build.log" 2>&1 \
    || { grep Error "$w/build.log" | head; exit 1; }
seeds="${SEEDS:-1 2 3}"; ok=1
for s in $seeds; do "$w/obj/Vtb_kws_soc" +verilator+rand+reset+2 +verilator+seed+$s > "$w/sim$s.log" 2>&1 & done; wait
for s in $seeds; do echo "seed $s: $(grep -E 'inferences|PASSED|ERROR|FAIL' "$w/sim$s.log" | head -4 | tr '\n' ' ')"; grep -q '^ALL TESTS PASSED' "$w/sim$s.log" || ok=0; done
if [ -n "${VWW:-}" ]; then
    v="$w/vww"; mkdir -p "$v"; BUILD=1 OUT="$v" bash "$repo/bench/vww/run.sh" "$VWW" "${IMAGES:-1}" > "$v/log" 2>&1 || { tail -5 "$v/log"; exit 1; }
    verilator --binary --timing -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD --x-initial unique --Mdir "$v/obj" "-GDIR=\"$v\"" -GIWORDS="$(wc -l < "$v/imem.hex")" \
        -GLW="$(wc -l < "$v/load.hex")" -GNI="$(wc -l < "$v/want.hex")" "$w/gate.v" "$repo/sim/models/CF_SRAM_1024x32.v" "$repo/bench/vww/tb_vww.sv" --top-module tb_vww \
        -j "${GLS_JOBS:-4}" > "$v/build.log" 2>&1 || { grep Error "$v/build.log" | head; exit 1; }
    for s in $seeds; do "$v/obj/Vtb_vww" +verilator+rand+reset+2 +verilator+seed+$s > "$v/sim$s.log" 2>&1 & done; wait
    for s in $seeds; do echo "vww seed $s: $(grep -E 'images|PASSED|ERROR|FAIL' "$v/sim$s.log" | head -4 | tr '\n' ' ')"; grep -q '^ALL TESTS PASSED' "$v/sim$s.log" || ok=0; done
fi
[ $ok = 1 ] || { echo "GLS FAILED"; exit 1; }
