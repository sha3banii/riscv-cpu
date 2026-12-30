#!/usr/bin/env bash
# MLPerf Tiny anomaly detection on the whole user design's core:   run.sh <ad01_int8.tflite> [n inputs]
# ACCEL=1: on the accelerator, 8 inputs at once.
# PYTHON: a Python with ai-edge-litert. The model comes from mlcommons/tiny,
# benchmark/training/anomaly_detection/trained_models/. docs/comparison.md has the results.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/../.."; n="${2:-2}"
o="${OUT:-$(mktemp -d)}"; mkdir -p "$o"; [ -n "${OUT:-}" ] || trap 'rm -rf "$o"' EXIT
acc="${ACCEL:-0}"; py=ad_model; l=load; [ "$acc" = 0 ] || { py=ad_accel; l=aload; }
PYTHONDONTWRITEBYTECODE=1 "${PYTHON:-python3}" "$here/$py.py" "$1" "$o" "$n" 2>&1 | grep -v INFO
riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -O2 -nostdlib -nostartfiles -ffreestanding -w $([ "$acc" = 0 ] || echo -DACCEL) -Ttext=0 "$here/start.S" "$here/ad.c" -lgcc -o "$o/ad.elf"
riscv64-unknown-elf-objcopy -O binary "$o/ad.elf" "$o/i.bin"
python3 -c "
import sys,struct;d=open(sys.argv[1],'rb').read();d+=bytes(-len(d)%4)
print('\n'.join('%08x'%w for w in struct.unpack('<%dI'%(len(d)//4),d)))" "$o/i.bin" > "$o/imem.hex"
np=$(ls "$o"/$l*.hex | wc -l)
verilator --binary --timing -DNN_FAST_SIM -Wno-fatal -Wno-WIDTH -O3 -CFLAGS -O2 -j 2 --Mdir "$o/obj" "-GDIR=\"$o\"" \
    -GIWORDS="$(wc -l < "$o/imem.hex")" -GNP="$np" -GNI="$n" -GACC="$acc" -I"$root/rtl" "$root"/rtl/*.sv "$root/sim/models/CF_SRAM_1024x32.v" \
    "$here/tb_ad.sv" --top-module tb_ad > "$o/build.log" 2>&1 || { grep -A4 Error "$o/build.log"; exit 2; }
a=(); for ((i = 0; i < np; i++)); do a+=("+L$i=$(wc -l < "$o/$l$i.hex")"); done
"$o/obj/Vtb_ad" "${a[@]}" | tee "$o/result.txt"
grep -q 'ALL TESTS PASSED' "$o/result.txt"
