#!/usr/bin/env bash
# bringup.c for the evaluation board:   build.sh <clone of github.com/chipfoundry/caravel_board> <out dir>
# VWW, PYTHON, IMAGES: see images.sh. Then, with the board on USB:
#   cd <clone>/firmware/chipignite/util && python3 caravel_hkflash.py <out dir>/bringup.hex
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; fw="$(cd "$1" && pwd)/firmware/chipignite"; o="$2"; mkdir -p "$o"
"$here/images.sh" "$o"
CC=riscv64-unknown-elf
$CC-gcc -O2 -w -march=rv32i_zicsr -mabi=ilp32 -D__vexriscv__ -ffreestanding -nostdlib -msmall-data-limit=0 $([ -n "${VWW:-}" ] || echo -DNO_VWW) -I"$o" -I"$fw" -I"$fw/generated" \
    -Wl,-Bstatic,-T,"$fw/sections.lds",--strip-debug -o "$o/bringup.elf" "$fw/crt0_vex.S" "$fw/isr.c" "$here/bringup.c" -lgcc
$CC-objcopy -O verilog "$o/bringup.elf" "$o/bringup.hex"
sed -i 's/@10/@00/' "$o/bringup.hex"          # the flash starts at 0x10000000
# The startup code copies .data from there word by word, so it must be aligned (short texts in .srodata moved it).
[ $((0x$($CC-nm "$o/bringup.elf" | awk '/ _fdata_rom$/ {print $1}') % 4)) = 0 ] || { echo "initial data not aligned"; exit 1; }
$CC-size "$o/bringup.elf"
