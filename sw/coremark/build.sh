#!/usr/bin/env bash
# Build CoreMark for this core: an ELF plus the imem/dmem $readmemh images.
#
#   sw/coremark/build.sh [march] [out_dir] [extra gcc flags...]
#     march    rv32i (default) or rv32im
#     out_dir  default: sw/coremark (the committed rv32i images live here)
#
# CoreMark run rules require the compiler flags to be stated: GCC 13.2
# (Ubuntu riscv64-unknown-elf), -O2, ITERATIONS=1, -mabi=ilp32. Sources
# come from the CoreMark checkout in ~/tools/coremark; the port layer
# (crt0.S, core_portme.*, ee_printf_stub.c, link.ld) is this directory.
# The file order matches the original sw/coremark/coremark.elf (byte-identical
# until 2026-12-20, when crt0.S started clearing .bss for real SRAM).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
march="${1:-rv32i}"
out="${2:-$here}"
shift $(( $# > 2 ? 2 : $# ))
cm=~/tools/coremark
mkdir -p "$out"
elf="$out/coremark.elf"
[ "$march" = rv32i ] || elf="$out/coremark_$march.elf"
base="${elf%.elf}"

riscv64-unknown-elf-gcc -march="$march" -mabi=ilp32 -O2 -nostdlib -nostartfiles -ffreestanding \
    -DITERATIONS=1 '-DFLAGS_STR="-O2"' "$@" -I"$here" -I"$cm" -T "$here/link.ld" \
    "$here/crt0.S" "$cm/core_main.c" "$cm/core_list_join.c" "$cm/core_matrix.c" \
    "$cm/core_state.c" "$cm/core_util.c" "$here/core_portme.c" "$here/ee_printf_stub.c" \
    -lgcc -o "$elf"

python3 "$here/../../riscv-arch-test-config/elf_to_hex.py" "$elf" "$base.imem.hex" "$base.dmem.hex" \
    .text .rodata,.data,.sdata > /dev/null
rm -f "$base.imem.hex.bin" "$base.dmem.hex.bin"
echo "$elf ($march): $(wc -l < "$base.imem.hex") imem words, $(wc -l < "$base.dmem.hex") dmem words"
