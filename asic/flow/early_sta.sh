#!/usr/bin/env bash
# Slow-corner timing before detailed routing:
#   PDK_ROOT=<dir with sky130A> early_sta.sh <run directory> [placed|routed]
# placed: after clock tree and repair, wires estimated from the placement.
# routed: after global routing and repair, wires from the global routes.
# OpenLane itself reports only the typical corner at these points. For the
# waiting time: openlane ... --to OpenROAD.ResizerTimingPostCTS (or ...PostGRT).
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; run=$(realpath --relative-to="$root" "$1"); mode=${2:-routed}
rc=$(sed -n 's/^rc="\(.*\)"$/\1/p' "$root/asic/nn_accel/run.sh")       # wire load, see there
[ "$mode" = placed ] && s=postcts || s=postgrt
step=$(cd "$root"; ls -d "$run"/*-openroad-resizertiming$s "$run"/*-riscvcpu-timing$s 2>/dev/null | tail -1 || true)
[ -n "$step" ] || { echo "no $s timing step in $run"; exit 1; }
out="$root/$run/early_$mode.rpt"
docker run --rm -v "$root":/work -v "$PDK_ROOT":/pdk:ro -e STEP="/work/$step" -e MODE="$mode" -e RC="${RC-$rc}" \
    -e PDK_LIB="${PDK_LIB:-/pdk/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__ss_100C_1v60.lib}" \
    "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" openroad -exit -no_splash /work/asic/flow/early_sta.tcl > "$out" 2>&1 \
    || { tail -5 "$out"; exit 1; }
awk -v m="$mode" '/^RESULT/{printf "%s, slow corner: cycle %.2fns = %.1fMHz, worst hold slack %.2fns\n", m, $3-$5, 1000/($3-$5), $7}' "$out"
echo "details: $out"
