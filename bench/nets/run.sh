#!/usr/bin/env bash
# Cycles of the layers of MLPerf Tiny's image classification and visual wake words on the accelerator:   run.sh
# PYTHON: a Python with numpy. nets.py adds the layers up; docs/comparison.md has the results.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/../.."; ad="$root/bench/ad"
o="${OUT:-$(mktemp -d)}"; mkdir -p "$o"; [ -n "${OUT:-}" ] || trap 'rm -rf "$o"' EXIT
PYTHONDONTWRITEBYTECODE=1 "${PYTHON:-python3}" "$here/layers.py" "$o"
riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -O2 -nostdlib -nostartfiles -ffreestanding -w -DACCEL -Ttext=0 "$ad/start.S" "$ad/ad.c" -lgcc -o "$o/a.elf"
riscv64-unknown-elf-objcopy -O binary "$o/a.elf" "$o/i.bin"
python3 -c "
import sys,struct;d=open(sys.argv[1],'rb').read();d+=bytes(-len(d)%4)
print('\n'.join('%08x'%w for w in struct.unpack('<%dI'%(len(d)//4),d)))" "$o/i.bin" > "$o/imem.hex"
verilator --binary --timing -DNN_FAST_SIM -Wno-fatal -Wno-WIDTH -O3 -CFLAGS -O2 -j 3 --Mdir "$o/obj" "-GDIR=\"$o\"" \
    -GIWORDS="$(wc -l < "$o/imem.hex")" -GNC="$(wc -l < "$o/cases.txt")" -I"$root/rtl" "$root"/rtl/*.sv "$root/sim/models/CF_SRAM_1024x32.v" \
    "$here/tb_layers.sv" --top-module tb_layers > "$o/build.log" 2>&1 || { grep -A4 Error "$o/build.log"; exit 2; }
"$o/obj/Vtb_layers" | tee "$o/result.txt"
grep -q 'ALL TESTS PASSED' "$o/result.txt"
