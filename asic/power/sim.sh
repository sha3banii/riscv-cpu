#!/usr/bin/env bash
# One inference on the synthesized gates (synth.sh first):
#   sim.sh <accel|cpu|cpu_tuned|accel64|vww64> [windows] [cycles per window]
# vww64: visual wake words (VWW=its .tflite, IMAGES=.npy, PYTHON as in bench/vww/run.sh), the others keyword spotting.
# Writes build/power/<mode>.vcd (sampled activity) and <mode>.txt (cycles,
# SRAM accesses, outputs wrong). accel runs on soc1.v, the CPU versions on soc0.v, accel64 and vww64 on soc2.v (4KB + 64KB).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/../.."; o="$root/build/power"; k="$root/bench/kws_accel"
mode=$1; nw=${2:-40}; wl=${3:-200}; a=0; m=$mode; [ "$mode" != accel ] || a=1; case $mode in *64) a=2; m=accel;; esac
ld="$root/sw/coremark/link.ld"; [ $a = 0 ] || ld="$k/link_accel.ld"
w="$o/$mode"; mkdir -p "$w"; extra=()
if [ $mode = vww64 ]; then
    BUILD=1 OUT="$w" "$root/bench/vww/run.sh" "$VWW" "${IMAGES:-1}"; cp "$w/imem.hex" "$w/i.hex"; cp "$w/load.hex" "$w/d.hex"; pc=0; extra=("$w/x.hex" "$w/want.hex")
else
python3 "$k/make_model.py" "$k/../kws/kws_model.h" "$w/kws_accel_model.h"
riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -O2 -w -nostdlib -nostartfiles -ffreestanding -ffunction-sections \
    -fdata-sections -Wl,--gc-sections -D"${m^^}" -DSELFTEST -DTESTS=1 -DMBOX=0x7C00 -I"$w" -T "$ld" \
    "$root/sw/coremark/crt0.S" "$k/kws_bench.c" -lgcc -o "$w/kws.elf"
hex() { riscv64-unknown-elf-objcopy -O binary "${@:3}" "$1" "$2.bin"; python3 -c "
import sys,struct;d=open(sys.argv[1],'rb').read();d+=bytes(-len(d)%4)
print('\n'.join('%08x'%x for x in struct.unpack('<%dI'%(len(d)//4),d)))" "$2.bin" > "$2.hex"; }
hex "$w/kws.elf" "$w/i" -j .text; hex "$w/kws.elf" "$w/d" -R .text
pc=$(riscv64-unknown-elf-nm "$w/kws.elf" | awk '$3=="infer_entry"{print $1}')
fi
# Functional models of the cells used, from the liberty file itself.
if [ ! "$o/cells$a.v" -nt "$o/soc$a.v" ]; then
    cells=$(grep -oE '^ *sky130_fd_sc_hd__\w+' "$o/soc$a.v" | sort -u | tr -d ' ' | grep -v dlclkp | tr '\n' ' ')
    (cd "$root/sim"; "${YOSYS:-yowasp-yosys}" -q -p "read_liberty -ignore_miss_func ../build/power/sky130_fd_sc_hd__tt_025C_1v80.lib; select -set u $cells; delete =* @u %d; write_verilog -noattr ../build/power/cells$a.v")
    # Latches change when their clock falls: their data is steady then, and a register that reads one at the edge that
    # opens it gets the old value, as in hardware. Open at once, that would be a race here.
    sed -i -E '/^  always @\*$/{N;s/always @\*\n    if \((.*)\) (\S+) = /always @(negedge \1)\n    \2 <= /}' "$o/cells$a.v"
fi
if [ ! -x "$o/obj$a/Vriscv_soc" ] || [ "$here/sim_gates.cpp" -nt "$o/obj$a/Vriscv_soc" ] || [ "$o/cells$a.v" -nt "$o/obj$a/Vriscv_soc" ]; then
    for s in 2 4; do sed "s/dlclkp_2/dlclkp_$s/" "$here/dlclkp_model.v"; done > "$o/dlclkp.v"
    verilator --cc --exe --build -j 4 --trace --trace-underscore --trace-depth 2 -O3 -MAKEFLAGS "OPT_FAST=-O1 OPT_SLOW=-O0" -Wno-fatal -Wno-lint -Wno-style --top-module riscv_soc \
        --Mdir "$o/obj$a" "$o/soc$a.v" "$o/cells$a.v" "$here/sram_count.v" "$o/dlclkp.v" "$here/sim_gates.cpp" > "$o/ver$a.log" 2>&1 || { grep -A3 -i error "$o/ver$a.log" | head -20; exit 2; }
fi
case $mode in accel|accel64) n=54000;; vww64) n=162800;; cpu) n=38000000;; cpu_tuned) n=19200000;; esac
"$o/obj$a/Vriscv_soc" "$w/i.hex" "$w/d.hex" "$pc" $n "$o/$mode.vcd" "$nw" "$wl" "${extra[@]}" | tee "$o/$mode.txt"
