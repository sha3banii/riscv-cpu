#!/usr/bin/env bash
# Energy of keyword spotting on given test clips, with glitches, on the laid-out chip:
#   clips.sh <records.bin> <clip number ...>       records.bin from bench/kws/accuracy.py; STA, WINDOWS as chip_power.sh
# First: MODE=accel64 chip_power.sh <run dir>, whose simulators this uses. Each clip's outputs are checked against TFLite's.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; o=build/power; w=$o/chip; rec=$1; shift
for c in "$@"; do
    d=$o/clip$c; mkdir -p $d
    python3 - "$rec" "$c" bench/kws/kws_model.h $d/kws_model.h <<'P'
import re, sys
rec, c, src, out = sys.argv[1:]; r = open(rec, 'rb').read()[int(c) * 502:][:502]; assert len(r) == 502
v = [x - 256 if x > 127 else x for x in r]; s = open(src).read()
for name, new in (('test_x', v[:490]), ('test_y', v[490:])):          # in place of the first of the program's own inputs
    m = re.search(r'static const int8_t ' + name + r'\[\d+\] = \{(.*?)\}', s, re.S)
    old = [x for x in m[1].replace('\n', ' ').split(',') if x.strip()]
    s = s[:m.start(1)] + ', '.join(map(str, new + old[len(new):])) + s[m.end(1):]
open(out, 'w').write(s)
P
    KWS_MODEL=$PWD/$d/kws_model.h BUILD=1 OUT=$PWD/$d CDEFS=-DTESTS=1 bash bench/kws_accel/run.sh soc > $d/log
    python3 -c "import sys; r = open(sys.argv[1], 'rb').read()[int(sys.argv[2]) * 502:][:490]; sys.exit(r not in open(sys.argv[3], 'rb').read() and 'the clip is not in the program')" "$rec" "$c" $d/d.bin
    n=chip_glitch_clip${c}_accel64
    sim() { $w/obj/Vriscv_soc $d/imem.hex $d/dmem.hex "$(riscv64-unknown-elf-nm $d/kws.elf | awk '$3=="infer_entry"{print $1}')" $1 $d/c.vcd $2 100; }
    sim "$(sim 54363 1 | awk '{print $2}')" ${WINDOWS:-50} > $o/$n.txt         # samples over this clip's own length
    sed -i '1,30s/\$timescale.*/$timescale 1ns $end/' $d/c.vcd
    $w/glitch_sim $w/chip.prep $d/c.vcd 100 $d/c > $d/glitch.log; rm $d/c.vcd
    sed "s|read_saif .*|read_saif -scope user_project_wrapper $d/c.saif|" $w/g.tcl > $d/g.tcl
    "${STA:-sta}" -no_splash -exit $d/g.tcl > $o/power_$n.txt 2>&1
    python3 asic/power/energy.py $n | grep uJ, ; grep -o "wrong.*" $o/$n.txt
done
