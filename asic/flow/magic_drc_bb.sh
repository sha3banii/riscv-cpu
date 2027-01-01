#!/usr/bin/env bash
# Magic DRC on a run's final GDS with the SRAM macros as LEF abstracts.
#
# OpenLane's Magic.DRC reads the macros' full transistor layout (14 of them:
# 6GB+, it ran WSL out of memory on 2026-12-21). Their internals are the
# waived compiler macro, so this keeps the LEF view (gds noduplicates) and
# checks everything else. ~13 minutes and ~2.3GB for the full chip; memory is
# capped so a runaway fails instead of taking WSL down.
#
# Usage: ./magic_drc_bb.sh <run dir>     writes <run dir>/magic_drc_bb/drc.rpt
#        PLANT=1 ./magic_drc_bb.sh <run dir>   same, with a met1 sliver planted
#          in the top cell: must report it (writes magic_drc_bb/planted/)
#        SRAM_LEF=<file> selects the macro's LEF (default CF_SRAM_1024x32)
#        ./magic_drc_bb.sh --selftest    a planted met1 sliver must be reported
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)
if [ "$1" = --selftest ]; then
  out=$(mktemp -d); top=selftest
  # Through a GDS file, like the real check. (On a cell just painted,
  # holding only the sliver, drc listall why comes back empty.)
  read_cmds="load selftest_src
box 0 0 10um 0.05um
paint metal1
box 20um 0 30um 10um
paint metal2
cellname rename selftest_src selftest
gds write $out/selftest.gds
cellname delete selftest
gds read $out/selftest.gds
load selftest"
else
  run="$(cd "$1" && pwd)"; out="$run/magic_drc_bb"; top="${TOP:-user_project_wrapper}"; mkdir -p "$out"
  abstract="lef read ${SRAM_LEF:-$here/../cf_sram/vendor/lef/CF_SRAM_1024x32.lef}
gds noduplicates true"
  # REAL=1: the macro's own GDS instead. For CF_SRAM_1024x32 that is the one to
  # use: its LEF blocks metal 2 over its own pins, so with the abstract every
  # power via is reported ("Can't overlap those layers"), and its public GDS is
  # small.
  [ -z "${REAL:-}" ] || abstract=""
  read_cmds="$abstract
gds read $(ls "$run"/*-magic-streamout/"$top".gds)
load $top${PLANT:+
box 1400um 20um 1400.05um 30um
paint metal1}"
  [ -z "${PLANT:-}" ] || { mkdir -p "$out/planted"; out="$out/planted"; }
fi
cat > "$out/drc.tcl" <<TCL
drc off
crashbackups stop
$read_cmds
select top cell
drc euclidean on
drc style drc(full)
drc check
set n 0
set f [open $out/drc.rpt w]
foreach {why boxes} [drc listall why] {
  puts \$f "[llength \$boxes] \$why"
  foreach b [lrange \$boxes 0 ${MAXBOX:-20}] { puts \$f "   \$b" }
  incr n [llength \$boxes]
}
puts \$f "COUNT \$n"; close \$f
quit -noprompt
TCL
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
ulimit -v 11000000
cd ~/tools/openlane2
PDK_ROOT=$(dirname "$pdk") PDK=sky130A MAGTYPE=maglef nix-shell --run \
  "magic -dnull -noconsole -rcfile $pdk/libs.tech/magic/sky130A.magicrc $out/drc.tcl" < /dev/null > "$out/drc.log" 2>&1
cat "$out/drc.rpt"
