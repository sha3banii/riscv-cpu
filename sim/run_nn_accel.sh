#!/usr/bin/env bash
# nn_accel against its reference model: four random seeds in parallel, under a
# minute. Extra arguments go to Verilator (e.g. -GNTESTS=200).
set -euo pipefail
cd "$(dirname "$0")/.."; o=$(mktemp -d); trap 'rm -rf "$o"' EXIT
verilator --binary --timing -Wno-fatal -Wno-WIDTH -O3 -j 4 --Mdir "$o" "$@" -Irtl \
    rtl/nn_accel.sv rtl/nn_accel_port.sv rtl/dmem_banked.sv rtl/sram_banks.sv rtl/keep_dup.sv \
    sim/models/CF_SRAM_1024x32.v sim/tb_nn_accel.sv --top-module tb_nn_accel > "$o/build.log" 2>&1 \
    || { grep -A5 Error "$o/build.log"; exit 2; }
for s in 1 2 3 4; do "$o/Vtb_nn_accel" +seed=$s > "$o/$s.log" 2>&1 & done; wait
for s in 1 2 3 4; do echo "seed $s: $(tail -${TAIL:-12} "$o/$s.log" | grep -v '^- ')"; done
[ "$(grep -l 'ALL TESTS PASSED' "$o"/?.log | wc -l)" = 4 ]
