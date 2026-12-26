#!/usr/bin/env bash
# Pre-layout timing of one module, mapped for speed and buffered (buffer.py):
#   unit_sta.sh <top> <name> <files...>     (STA=path to OpenSTA)
# Prints the shortest cycle per corner and the worst endpoints, by register name.
# DEFS: Verilog defines, e.g. -DNN_CLKGATE.
# CK: clock port (default clk_i). For the whole chip: soc_sta.sh.
# D: delay target for the mapping (ps, typical corner; default as fast as possible).
# IN: arrival time of the inputs after the clock edge (ns, default 0).
set -euo pipefail
top=$1; n=$2; shift 2
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; o=build/power; w=$o/u_$n; mkdir -p $w
L=$o/sky130_fd_sc_hd__tt_025C_1v80.lib; y="${YOSYS:-yowasp-yosys}"
printf 'set_driving_cell sky130_fd_sc_hd__buf_2\nset_load 10.0 [all_outputs]\n' > $w/abc.constr
printf "strash\nifraig\nscorr\ndch\nmap -B 0.2 -D ${D:-1000}\ntopo\nbuffer -N 10 -S 750.0\nupsize -D ${D:-1000}\ndnsize -D ${D:-1000}\nstime -p\n" > $w/abc.script
src="$*"
cat > $w/s.ys <<Y
read_liberty -lib -ignore_miss_func $L
read_verilog -sv -DSYNTHESIS ${DEFS:-} $src
${CHPARAM:-}
synth -booth -top $top -flatten
dfflibmap -liberty $L
abc -liberty $L -constr $w/abc.constr -script $w/abc.script -dont_use *lpflow* -dont_use *probe*
opt_clean -purge
rename -enumerate -pattern zz%_
write_json $w/a.json
Y
if [ -z "${REUSE:-}" ]; then     # REUSE=1: only the timing again
# From sim/, where the instruction memory's default image path resolves.
sed -E 's#(^|[ =])(build/|rtl/|asic/)#\1../\2#g' $w/s.ys > $w/s2.ys
(cd sim; $y -q ../$w/s2.ys) > $w/s.log 2>&1 || { grep ERROR $w/s.log; exit 1; }
sed "s/'riscv_soc'/'$top'/" "$here/buffer.py" > $w/buffer.py
python3 $w/buffer.py $L $o/CF_SRAM_1024x32_tt_180V_25C.lib $w/a.json $w/b.json > $w/buf.log
$y -q -p "read_json $w/b.json; write_verilog -noattr -noexpr $w/b.v; tee -q -o $w/stat.txt stat -liberty $L"
fi
for c in tt_025C_1v80 ss_100C_1v60; do
cat > $w/$c.tcl <<T
read_liberty $o/sky130_fd_sc_hd__$c.lib
${SRAM:+read_liberty $o/CF_SRAM_1024x32_$([ $c = tt_025C_1v80 ] && echo tt_180V_25C || echo ss_160V_100C).lib}
read_verilog $w/b.v; link_design $top
create_clock -name clk -period 10 [get_ports ${CK:-clk_i}]
${XSDC:-}
set_propagated_clock [all_clocks]
set_input_delay ${IN:-0} -clock clk [all_inputs]
set_output_delay 0 -clock clk [all_outputs]
set_wire_load_model -name Small
report_checks -path_delay max -group_path_count 6000 -endpoint_path_count 1 -format full
T
"${STA:-sta}" -no_splash -exit $w/$c.tcl > $w/$c.rpt & done; wait
grep 'Chip area' $w/stat.txt | tail -1
python3 - $w $top <<'P'
import json, re, sys
w, top = sys.argv[1:]; d = json.load(open(w + '/b.json'))['modules'][top]; b = {}
for k, v in d['netnames'].items():
    if not re.match(r'_|zz\d|fobuf|ctsbuf', k):
        for i, x in enumerate(v['bits']): b.setdefault(x, f'{k}[{i}]')
def name(c):
    q = d['cells'].get(c, {}).get('connections', {}).get('Q'); return b.get(q[0], c) if q else c
short = lambda s: re.sub(r'\[\d+\]', '', s)
for c in ('tt_025C_1v80', 'ss_100C_1v60'):
    seen = {}
    for p in open(f'{w}/{c}.rpt').read().split('Startpoint: ')[1:]:
        s = p.split()[0]; e = re.search(r'Endpoint: (\S+)', p)[1]; m = re.search(r'(-?[\d.]+)\s+slack', p)
        if m: seen.setdefault((short(name(s)), short(name(e))), []).append(10 - float(m[1]))
    l = sorted(((max(v), k, len(v)) for k, v in seen.items()), reverse=True)
    print(c, f'cycle {l[0][0]:.2f}ns = {1000 / l[0][0]:.0f}MHz')
    for t, (s, e), k in l[:18 if c[0] == 's' else 0]: print(f'  {t:6.2f}  {s} -> {e}  ({k})')
P
