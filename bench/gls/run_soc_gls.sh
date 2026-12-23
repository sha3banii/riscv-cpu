#!/usr/bin/env bash
# Gate-level simulation of a routed Caravel wrapper run: the final netlist
# (after buffering, clock tree, hold and antenna repair), its cells turned into
# plain logic from their liberty functions, in place of the RTL under
# sim/tb_soc.sv (CoreMark loaded, run and read back over Wishbone).
# Zero-delay: it checks function; timing is STA's job. Registers start at
# random values (seeds 1..3), so it also shows that reset is enough.
#
#   bench/gls/run_soc_gls.sh <run dir>
#   GLS_MUTANT=<0..1>: turn the xor2 at that fraction of the netlist into an or2
#     and test that copy instead. Most must FAIL: 5 of 7 did on runs/c4 (an xor whose
#     inputs are never both 1 under CoreMark can't be seen).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"; run="$(cd "$1" && pwd)"
work="$run/gls${GLS_MUTANT:+_mutant_$GLS_MUTANT}"; mkdir -p "$work"
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)
cp "$(ls "$run"/*-openroad-fillinsertion/user_project_wrapper.nl.v | tail -1)" "$work/final.v"
if [ -n "${GLS_MUTANT:-}" ]; then
  python3 - "$work/final.v" "$GLS_MUTANT" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
hits = [m for m in re.finditer(r"sky130_fd_sc_hd__xor2_\d+ ", s)]
m = hits[int(len(hits)*float(sys.argv[2]))]; print("altered:", s[m.start():m.end()+12].split("(")[0])
open(sys.argv[1], "w").write(s[:m.start()] + "sky130_fd_sc_hd__or2_1 " + s[m.end():])
PY
fi
cat > "$work/conv.ys" <<YS
read_liberty -ignore_miss_func -overwrite $pdk/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib
read_verilog $repo/asic/cf_sram/CF_SRAM_1024x32_blackbox.v $work/final.v
hierarchy -top user_project_wrapper
delete t:sky130_fd_sc_hd__diode_2 t:sky130_*__decap* t:sky130_*__fill* t:sky130_*__tap*
flatten
opt_clean
write_verilog -noattr $work/gate.v
YS
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
(cd ~/tools/openlane2 && nix-shell --run "yosys -q -s $work/conv.ys") > "$work/conv.log" 2>&1 || { tail -5 "$work/conv.log"; exit 1; }
# The black box's stub would clash with the simulation model.
python3 - "$work/gate.v" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
print("unmapped sky130 cells left:", len(re.findall(r"^\s*sky130_", s, re.M)), " SRAMs:", len(re.findall(r"^\s*CF_SRAM_1024x32 ", s, re.M)))
PY
cd "$repo/sim"
verilator --binary --timing -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD --x-initial unique --Mdir "$work/obj" \
  "$work/gate.v" models/CF_SRAM_1024x32.v tb_soc.sv --top-module tb_soc -j ${GLS_JOBS:-8} > "$work/build.log" 2>&1 || { grep Error "$work/build.log" | head; exit 1; }
for s in 1 2 3; do "$work/obj/Vtb_soc" +verilator+rand+reset+2 +verilator+seed+$s > "$work/sim$s.log" 2>&1 & done; wait
for s in 1 2 3; do echo "seed $s: $(grep -E 'core cycles|PASSED|FAILED' "$work/sim$s.log" | tr '\n' ' ')"; done
passed=$(cat "$work"/sim[123].log | grep -c "^ALL TESTS PASSED" || true)
[ "$passed" = 3 ] || { echo "GLS FAILED ($passed of 3 seeds passed)"; exit 1; }
