#!/usr/bin/env bash
# Our design alone in Icarus Verilog, for what Verilator can't see (unknown values):   run.sh kws | vww [plusargs: +stop]
# Minutes for vww's first pass, half an hour for a whole run. Before any whole-Caravel run after a change to the RTL. SV2V: sv2v's path. vww: VWW, PYTHON, IMAGES (one image) as for bench/vww/run.sh.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"; t="$1"; shift
o="${OUT:-$(mktemp -d)}"; mkdir -p "$o"; [ -n "${OUT:-}" ] || trap 'rm -rf "$o"' EXIT
d=(-DSYNTHESIS -DSIM_CLKGATE -DNN_FAST_SIM -DWITH_ACCEL)
if [ "$t" = vww ]; then
    d+=(-DDATA_64K); BUILD=1 OUT="$o" bash "$root/bench/vww/run.sh" "${VWW:?}" "${IMAGES:-1}" > "$o/log"; passes=12
    echo "$(head -1 "$o/want.hex") ffff" | tr ' ' '\n' > "$o/want32.hex"; xw=6912; [ "$(wc -l < "$o/x.hex")" = 6912 ] || { echo "one image only"; exit 2; }
else
    OUT="$o" CDEFS=-DTESTS=1 bash "$root/bench/kws_accel/run.sh" soc > "$o/log" 2>&1 || grep -q "1 inferences.* 0 outputs wrong" "$o/log" || { tail -5 "$o/log"; exit 2; }   # its testbench wants 4 inputs
    awk '{printf "%04x%s\n", 4*(NR-1), $1}' "$o/dmem.hex" > "$o/load.hex"; printf '0\nffffffff\n' > "$o/want32.hex"; xw=0; passes=1   # its answer: the number of wrong outputs
fi
cd "$root"; f=$(python3 -c "
import json; print(' '.join(v.replace('dir::../../', '') for v in json.load(open('asic/caravel_wrapper/config_accel.json'))['VERILOG_FILES'] if 'blackbox' not in v))")
"${SV2V:-sv2v}" "${d[@]}" --top=user_project_wrapper $f -w "$o/soc.v"
cd "$o"; iverilog -g2012 "-DAC=dut.u_soc.u_core.gen_dmem_sram.g_accel.u_accel_port.u_accel" -DIW="$(wc -l < imem.hex)" -DLW="$(wc -l < load.hex)" -DXW=$xw -DPASSES=$passes \
    -s tb -o t.vvp "$here/tb.v" soc.v "$root/sim/models/CF_SRAM_1024x32.v"
vvp -n t.vvp "$@" | tee result.txt; grep -q 'ALL TESTS PASSED' result.txt
