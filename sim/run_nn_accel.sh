#!/usr/bin/env bash
# nn_accel against its reference model: four random seeds (SEEDS="1 2 3 4") in parallel,
# about 7 minutes; with -GNTESTS=200 a little over one. Extra arguments go to Verilator.
set -euo pipefail
cd "$(dirname "$0")/.."; o=$(mktemp -d); trap 'rm -rf "$o"' EXIT; seeds="${SEEDS:-1 2 3 4}"
verilator --binary --timing -Wno-fatal -Wno-WIDTH -O3 -j 4 --Mdir "$o" "$@" -Irtl \
    rtl/nn_cells.sv rtl/nn_accel.sv rtl/nn_accel_port.sv rtl/dmem_banked.sv rtl/sram_banks.sv rtl/keep_dup.sv \
    sim/models/CF_SRAM_1024x32.v sim/tb_nn_accel.sv --top-module tb_nn_accel > "$o/build.log" 2>&1 \
    || { grep -A5 Error "$o/build.log"; exit 2; }
for s in $seeds; do "$o/Vtb_nn_accel" +seed=$s > "$o/$s.log" 2>&1 & done; wait
for s in $seeds; do echo "seed $s: $(tail -${TAIL:-12} "$o/$s.log" | grep -v '^- ')"; done
[ "$(grep -l 'ALL TESTS PASSED' "$o"/*.log | wc -l)" = "$(wc -w <<< "$seeds")" ]
