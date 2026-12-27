#!/usr/bin/env bash
# The checks of a finished layout that cost hours in OpenLane, without the repeats:
#   PDK_ROOT=<dir with sky130A> check_layout.sh <run directory> [lvs] [feol] [beol] [magic]
#   lvs   fast_lvs.py on Magic's extraction: seconds (netgen: over an hour)
#   feol  KLayout's rules for the transistor layers: 7 minutes. Swapped cells fail here
#   beol  KLayout's rules for metal and grid: 20 minutes, and 10GB, so run it alone
#   magic Magic's rules on the real GDS, SRAM contents included: 45 minutes, 7GB
# Default: lvs feol. The router checks its own metal, and ChipFoundry's precheck repeats
# netgen's LVS and all of KLayout's rules on the file to submit: run "magic" and the
# precheck once, on the final layout.
# Run OpenLane without its own copies: run_accel.sh does, unless FULL_CHECKS=1.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; run=$(realpath --relative-to="$root" "$1"); shift
[ $# -gt 0 ] || set -- lvs feol
top=user_project_wrapper; cd "$root"; out="$run/checks"; mkdir -p "$out"; rc=0
last() { ls -d "$run"/*-"$1" | tail -1; }
gds=$(last magic-streamout)/$top.gds
box() { docker run --rm -v "$root":/work -v "$PDK_ROOT":/pdk:ro -e PDK_ROOT=/pdk -e PDK=sky130A -e MAGTYPE=maglef -w /work "$@"; }
image="${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}"
kl() { # name feol beol offgrid
  local s=$SECONDS
  box "$image" klayout -b -zz -r /pdk/sky130A/libs.tech/klayout/drc/sky130A_mr.drc -rd input="/work/$gds" -rd topcell=$top \
    -rd report="/work/$out/klayout_$1.xml" -rd feol="$2" -rd beol="$3" -rd offgrid="$4" -rd floating_metal=false -rd seal=true \
    -rd threads=2 > "$out/klayout_$1.log" 2>&1 || { echo "klayout $1: did not finish"; return 1; }
  local n; n=$(grep -c '<item>' "$out/klayout_$1.xml" || true)
  echo "klayout $1: $n violations, $((SECONDS - s))s"; [ "$n" = 0 ]
}
for c in "$@"; do case $c in
  lvs) python3 "$root/asic/flow/fast_lvs.py" "$(last magic-spiceextraction)/$top.spice" "$(last openroad-fillinsertion)/$top.pnl.v" $top || rc=1 ;;
  feol) kl feol true false false || rc=1 ;;
  beol) kl beol false true true || rc=1 ;;
  magic)
    s=$SECONDS
    cat > "$out/magic.tcl" <<T
drc off
crashbackups stop
gds read /work/$gds
load $top
select top cell
drc euclidean on
drc style drc(full)
drc check
set n 0
set f [open /work/$out/magic.rpt w]
foreach {why boxes} [drc listall why] {
  puts \$f "[llength \$boxes] \$why"
  foreach b \$boxes { puts \$f "   \$b" }
  incr n [llength \$boxes]
}
puts \$f "COUNT \$n"; close \$f
quit -noprompt
T
    rm -f "$out/magic.rpt"
    box -m 9g "$image" magic -dnull -noconsole -rcfile /pdk/sky130A/libs.tech/magic/sky130A.magicrc "/work/$out/magic.tcl" < /dev/null > "$out/magic.log" 2>&1 || true
    if [ -s "$out/magic.rpt" ]; then grep -vE '^   ' "$out/magic.rpt"; echo "magic: $((SECONDS - s))s"; else echo "magic: did not finish"; fi
    grep -qx 'COUNT 0' "$out/magic.rpt" 2>/dev/null || rc=1 ;;
  *) echo "unknown check $c"; exit 2 ;;
esac; done
exit $rc
