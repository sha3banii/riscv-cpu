#!/usr/bin/env bash
# nextpnr (openXC7/nextpnr, himbaechel, chipdb xc7a50t: the 35T is the same die) for
# fpga_top_kws: pnr.sh <dir of synth.sh> [seed] [more nextpnr arguments]
set -euo pipefail
cd "$(dirname "$0")/.."; o=$1; seed=${2:-1}; shift $(( $# < 2 ? $# : 2 ))
r="$o/s$seed"; mkdir -p "$r"
"${NEXTPNR:-nextpnr-himbaechel}" --device xc7a35tcsg324-1 --json "$o/kws.json" -o xdc=fpga/arty_a7_35t.xdc -o fasm="$r/kws.fasm" \
    --seed "$seed" --timing-allow-fail --report "$r/report.json" --detailed-timing-report -q -l "$r/pnr.log" "$@"
grep -E "Max frequency|Device utilisation" "$r/pnr.log" | tail -3
