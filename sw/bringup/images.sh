#!/usr/bin/env bash
# The three programs bringup.c loads into our chip, as C headers:   images.sh <out dir>
# VWW=<vww_96_int8.tflite>, PYTHON as bench/vww/run.sh; without VWW, build bringup.c with -DNO_VWW. IMAGES: default 2.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; o="$1"; mkdir -p "$o"; w="$(mktemp -d)"; trap 'rm -rf "$w"' EXIT
riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -nostdlib -nostartfiles -T "$root/bench/random/link.ld" \
    -o "$w/smoke.elf" "$root/bench/caravel/soc_smoke/soc_smoke.S"
riscv64-unknown-elf-objcopy -O binary -j .text "$w/smoke.elf" "$w/i.bin"
od -An -v -tx4 -w4 "$w/i.bin" | tr -d ' ' > "$w/i.hex"; : > "$w/d.hex"
python3 "$root/sw/caravel_fw/gen_image.py" "$w/i.hex" "$w/d.hex" "$o/smoke_image.h"
# Keyword spotting; the number of inferences is the 4th result word, written by the firmware. BUILD: no simulation.
BUILD=1 OUT="$w/kws" CDEFS="-DRUNS_WORD=3" bash "$root/bench/kws_accel/run.sh" soc > "$w/log" || { cat "$w/log"; exit 1; }
[ "$(wc -l < "$w/kws/imem.hex")" -le 1024 ] || { echo "the program exceeds 4KB"; exit 1; }
python3 "$root/sw/caravel_fw/gen_image.py" "$w/kws/imem.hex" "$w/kws/dmem.hex" "$o/kws_image.h"
if [ -n "${VWW:-}" ]; then
    BUILD=1 OUT="$w/vww" bash "$root/bench/vww/run.sh" "$VWW" "${IMAGES:-2}"
    python3 "$root/bench/caravel/vww/image.py" "$w/vww" "$o/vww_image.h"
fi
cp "$root/sw/caravel_fw/fast_flash.h" "$o/"
