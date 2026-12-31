#!/usr/bin/env bash
# The reduced visual wake words network's layers on NVDLA nv_small, simulated, every output checked:   run.sh <nvdla/hw checkout> [work dir]
# The checkout must have been built for nv_small (outdir/nv_small). PYTHON: with numpy. docs/comparison.md has the results.
# Half a minute. LAT: memory latency in cycles, default 20.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; hw="$(cd "$1" && pwd)"; o="${2:-$(mktemp -d)}"; mkdir -p "$o/k" "$o/r"; cp "$here"/{h.cpp,conv.py,cg.v,layer.py,vww.py} "$o"; cd "$o"
v="$hw/outdir/nv_small"; py="${PYTHON:-python3}"
"$py" - "$v" <<'P'
import glob, json, re, sys
d = {}
for f in glob.glob(sys.argv[1] + '/spec/manual/NVDLA_*.h'):
    for l in open(f, errors='replace'):
        m = re.match(r'#define NVDLA_(\w+?)_((?:S|D)_\w+_0)\s+_MK_ADDR_CONST\((0x\w+)\)', l)
        if m: d['NVDLA_' + m[1] + '.' + m[2]] = int(m[3], 16)
json.dump(d, open('regs.json', 'w'))
P
t=dc_8x16x128_3x3x128x32_int8; "$py" conv.py "$hw/verif/tests/trace_tests/nv_small/$t" "t_$t"      # its register settings are the template
if [ ! -x obj/VNV_nvdla ]; then
    inc=(); while read -r d; do inc+=("-y" "$d" "-I$d"); done < <(find "$v/vmod" -type d ! -path '*rams*')
    verilator --cc --exe --build -j 4 -O3 -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0" -CFLAGS -w -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Wno-BLKANDNBLK --no-timing \
        -DSYNTHESIS -DDESIGNWARE_NOEXIST -DNO_PLI -DVIVA_PLUGIN_PIPE_DISABLE_ASSERTIONS -DDISABLE_TESTPOINTS "${inc[@]}" -y "$v/vmod/rams/fpga/small_rams" \
        cg.v $(grep -rlE --include='*.v' 'module (write_ig|read_ig|read_eg)_arb\b' "$v/vmod") $(find "$v/vmod" -name NV_nvdla.v | head -1) h.cpp --top-module NV_nvdla --Mdir obj > build.log 2>&1 || { grep -m5 Error build.log; exit 2; }
fi
"$py" vww.py jobs | sed -E "s/ ([12]) 20/ \1 ${LAT:-20}/" | xargs -P 4 -L 1 sh -c "'$py' layer.py \"\$@\" > r/\$1 2>&1" _
"$py" vww.py sum
