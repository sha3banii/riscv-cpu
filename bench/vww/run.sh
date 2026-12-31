#!/usr/bin/env bash
# MLPerf Tiny visual wake words on the whole user design with 4KB + 64KB memory:   run.sh <vww_96_int8.tflite> [n | images.npy]
# n generated images, or a file of int8 images [n][96][96][3]. PYTHON: a Python with ai-edge-litert. The model comes from
# mlcommons/tiny, benchmark/training/visual_wake_words/trained_models/. VDEFS: more defines for the RTL.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/../.."
o="${OUT:-$(mktemp -d)}"; mkdir -p "$o"; [ -n "${OUT:-}" ] || trap 'rm -rf "$o"' EXIT
PYTHONDONTWRITEBYTECODE=1 "${PYTHON:-python3}" "$here/vww_model.py" "$1" "$o" "${2:-3}" 2>&1 | grep -v "INFO"
riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -O2 -nostdlib -nostartfiles -ffreestanding -w -DSTACK=0x8FFB0 -Ttext=0 -Wl,--section-start=.rodata=0x8FE80 \
    -I"$o" -I"$here/../kws_accel" "$here/../ad/start.S" "$here/vww.c" -lgcc -o "$o/vww.elf"
hex() { python3 -c "
import sys,struct;d=open(sys.argv[1],'rb').read();d+=bytes(-len(d)%4);b=int(sys.argv[2],0)
print('\n'.join(('%04x'%(b+4*i) if b else '')+'%08x'%w for i,w in enumerate(struct.unpack('<%dI'%(len(d)//4),d))))" "$1" "$2"; }
riscv64-unknown-elf-objcopy -O binary -j .text "$o/vww.elf" "$o/i.bin"; hex "$o/i.bin" 0 > "$o/imem.hex"
riscv64-unknown-elf-objcopy -O binary -j .rodata "$o/vww.elf" "$o/r.bin"; hex "$o/r.bin" 0xFE80 >> "$o/load.hex"
[ -z "$(riscv64-unknown-elf-size -A "$o/vww.elf" | awk '/^\.s?(data|bss)/ && $2 > 0')" ] || { echo "vww.c has variables; none are loaded"; exit 2; }
echo "program: $(wc -l < "$o/imem.hex") of 1024 words, constants: $(stat -c %s "$o/r.bin") of 128 bytes"
[ "$(wc -l < "$o/imem.hex")" -le 1024 ] && [ "$(stat -c %s "$o/r.bin")" -le 128 ] || exit 2
[ -z "${BUILD:-}" ] || exit 0        # only the files (asic/power/sim.sh)
verilator --binary --timing -DNN_FAST_SIM -DWITH_ACCEL -DDATA_64K ${VDEFS:-} -Wno-fatal -Wno-WIDTH -O3 -CFLAGS -O2 -j 3 --Mdir "$o/obj" "-GDIR=\"$o\"" \
    -GIWORDS="$(wc -l < "$o/imem.hex")" -GLW="$(wc -l < "$o/load.hex")" -GNI="$(wc -l < "$o/want.hex")" -I"$root/rtl" "$root"/rtl/*.sv \
    "$root/sim/models/CF_SRAM_1024x32.v" "$here/tb_vww.sv" --top-module tb_vww > "$o/build.log" 2>&1 || { grep -A4 Error "$o/build.log"; exit 2; }
"$o/obj/Vtb_vww" | tee "$o/result.txt"
grep -q 'ALL TESTS PASSED' "$o/result.txt"
