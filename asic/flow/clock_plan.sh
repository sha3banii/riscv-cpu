#!/usr/bin/env bash
# Which registers and SRAMs should get their clock later, and by how much:
#   PDK_ROOT=<dir with sky130A> clock_plan.sh <run directory> "13 12.8 12.6 ..." <new file> [file of the run]
# Works on a run up to OpenROAD.ResizerTimingPostCTS, built with CLOCK_TREE. Tries the
# cycle times in turn (cold slow corner, ideal clocks: without the variation allowance on
# the clock tree itself, so the real cycle comes out longer) and keeps the delays of the shortest one that works, added to those the
# run was built with. Then repeat the clock tree from the same placement:
#   CLOCK_TREE=user_clock2 CLOCK_TREE_EXTRA=/work/<new file> run_accel.sh --run-tag next \
#     --from RiscvCpu.SRAMClockCTS --with-initial-state <n>-openroad-detailedplacement/state_out.json ...
# CAP: the most delay to add (default 1.2ns). ROUTED=0: wires from the placement instead of
# a global route (2 minutes instead of 5, but too short by 0.5ns or more on this chip).
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; run=$(realpath --relative-to="$root" "$1"); new="$3"; old="${4:-}"
rc=$(sed -n 's/^rc="\(.*\)"$/\1/p' "$root/asic/nn_accel/run.sh")
step=$(cd "$root"; ls -d "$run"/*-openroad-resizertimingpostcts | tail -1); raw=$(mktemp -d); trap 'rm -rf "$raw"' EXIT
docker run --rm -v "$root":/work -v "$raw":/out -v "$PDK_ROOT":/pdk:ro -e STEP="/work/$step" -e PERIODS="$2" -e CAP="${CAP:-1.2}" -e ROUTED="${ROUTED:-1}" -e RC="$rc" -e OUT=/out/plan \
    -e PDK_LIB="/pdk/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__ss_n40C_1v60.lib /work/asic/cf_sram/vendor/lib/CF_SRAM_1024x32_ss_160V_n40C.lib" \
    "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" openroad -exit -no_splash /work/asic/flow/clock_plan.tcl 2>&1 | grep -E '^(propagated|registers|period|   [0-9]|Error|\[ERROR)'
[ -s "$raw/plan" ] || { echo "nothing to add"; : > "$raw/plan"; }
python3 -I - "$new" "$raw/plan" $old <<'P'
import sys
d = {}
for f in sys.argv[2:]:
    for l in open(f):
        n, v = l.split()
        if not n.startswith("clktree"): d[n] = d.get(n, 0) + float(v)   # the gates follow their registers
d = {n: v for n, v in d.items() if v >= 0.08}
open(sys.argv[1], "w").write("".join(f"{n} {v:.3f}\n" for n, v in sorted(d.items())))
print(f"{len(d)} clock pins later, by up to {max(d.values(), default=0):.2f}ns: {sys.argv[1]}")
P
