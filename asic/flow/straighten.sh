#!/usr/bin/env bash
# Finds signal nets of a routed layout whose wire is far longer than needed (global routing
# sends some around the chip, and new buffers inherit the guides of the wire they split)
# and plans a short way for each: around the macros, away from crowded areas. Clock nets stay.
#   straighten.sh <routed run> <edits file>     then route it as in routed_eco.sh
#   MIN=250 RATIO=1.6   detour in um and wire length over the half perimeter to act on
#   SKIP="net ..."      leave these
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; run=$(realpath "$1")
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
cp "$(ls "$run"/*detailedroutingantennarepair/user_project_wrapper.odb | tail -1)" "$w/in.odb"
cat > "$w/dump.tcl" <<'T'
read_db /w/in.odb
set b [ord::get_db_block]
set f [open /w/macros.txt w]
foreach i [$b getInsts] { set r [$i getBBox]; if { [$r getDY] > 2720 } { puts $f "[$r xMin] [$r yMin] [$r xMax] [$r yMax]" } }
close $f
set f [open /w/nets.txt w]
set g [open /w/guides.txt w]
foreach net [$b getNets] {
    if { [$net isSpecial] } { continue }
    foreach q [$net getGuides] { set r [$q getBox]; puts $g "[[$q getLayer] getName] [$r xMin] [$r yMin] [$r xMax] [$r yMax]" }
    set wire [$net getWire]
    set o [$net getFirstOutput]
    if { $wire == "NULL" || $o == "NULL" || [llength [$net getBTerms]] || [$wire getLength] < 200000 } { continue }
    set p {}
    foreach t [$net getITerms] { set r [$t getBBox]; lappend p [expr {([$r xMin]+[$r xMax])/2}] [expr {([$r yMin]+[$r yMax])/2}] }
    set r [$net getTermBBox]
    puts $f "[string map {\\ ""} "[$net getName] [[$o getInst] getName]/[[$o getMTerm] getName]"] [[[$o getInst] getMaster] getName] [$wire getLength] [expr {[$r dx]+[$r dy]}] $p"
}
close $f; close $g
T
docker run --rm -v "$w":/w "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" openroad -exit -no_splash /w/dump.tcl > "$w/dump.log" 2>&1 || { tail -5 "$w/dump.log"; exit 1; }
python3 "$root/asic/flow/straighten.py" "$w" "$2"
