#!/usr/bin/env bash
# Timing repair of a routed layout by small edits, so that nearly all wires stay as they
# are. A new global route moves everything: two routes from almost the same
# netlist came out 1.2ns apart (13.83 and 15.03ns estimated), and repairs based on one
# don't hold in the next.
#   STA=<OpenSTA 3.x> PDK_ROOT=<dir with sky130A> routed_eco.sh <routed run> <edits file> [seconds]
# Then ROUTED_EDITS=/work/<edits file> run_accel.sh --from RiscvCpu.DetailedRoutingAntennaRepair
#   --with-initial-state <that run's detailedroutingantennarepair/state_out.json> ...
# routes the touched nets again, and signoff_sta.sh measures the result.
#   BUFS=<file>   new buffers behind outputs over their load limit (routed_eco_sites.py)
#   MOVES="<register>=<clock buffer> ..." earlier clock for registers with time before them;
#                 the buffer must be further up the register's own clock branch
#   FORCE="<cell>=<master> ..."  exchanges to make whatever they do for setup
#   MOVEPASS=1    searches such moves itself, also of whole clock gates with their registers
#   HOLDMIN=0.03  hold margin (fast corner) that a change must leave, ns
#   PERIOD=13.0   clock period to aim for
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; run=$(realpath "$1"); edits=$(realpath "$2")
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
odb=$(ls "$run"/*detailedroutingantennarepair/user_project_wrapper.odb | tail -1)
cp "$odb" "$w/in.odb"; cp "${BUFS:-/dev/null}" "$w/bufs.txt"
cat > "$w/dump.tcl" <<'T'
read_db /w/in.odb
set b [ord::get_db_block]
set f [open /w/cells.txt w]
foreach i [$b getInsts] { set r [$i getBBox]; puts $f "[string map {\\ ""} [$i getName]] [[$i getMaster] getName] [$r xMin] [$r yMin] [$r xMax] [$r yMax] [$i getOrient] [$i getPlacementStatus]" }
close $f
set f [open /w/widths.txt w]
foreach l [[ord::get_db] getLibs] { foreach m [$l getMasters] { puts $f "[$m getName] [$m getWidth]" } }
close $f
set f [open /w/rows.txt w]
foreach r [$b getRows] { set r [$r getBBox]; puts $f "[$r xMin] [$r yMin] [$r xMax]" }
close $f
T
docker run --rm -v "$w":/w "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" openroad -exit -no_splash /w/dump.tcl > "$w/dump.log" 2>&1 || { tail -5 "$w/dump.log"; exit 1; }
(cd "$w" && python3 "$root/asic/flow/routed_eco_sites.py" "$run")
ROOT=$root WORK=$w SDC=$root/asic/caravel_wrapper/user_project_wrapper.sdc SECS=${3:-600} PERIOD=${PERIOD:-13.0} CLKPASS=1 \
    "$STA" -exit "$root/asic/flow/routed_eco.tcl" > "$w/eco.log" 2>&1 || true
grep -v '^Warning' "$w/eco.log" > "${edits%.txt}.log"
grep '^ECO' "$w/eco.log" || true; grep -q '^ECO end' "$w/eco.log" || { tail -5 "$w/eco.log"; exit 1; }
python3 - "$w" "$edits" <<'P'
import sys
w, out = sys.argv[1:]; d = {}; short = lambda m: m.replace("sky130_fd_sc_hd__", "")
for l in open(w + "/eco.log"):
    p = l.split()
    if l.startswith("KEEP place"): d[p[2]] = f"place {p[2]} {short(p[3])} {p[4]}"
    elif l.startswith("KEEP clkswap"): d[p[2]] = f"clkswap {p[2]} {short(p[3])}"
    elif l.startswith("MOVE"): d["clock " + p[1]] = f"clock {p[1]} {p[2]}"
open(out, "w").write("\n".join(sorted(d.values())) + "\n" + open(w + "/bufat.txt").read())
P
echo "$(grep -c . "$edits") edits in $edits"
