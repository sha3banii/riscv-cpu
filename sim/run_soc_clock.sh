#!/usr/bin/env bash
# The core clock's switch (tb_soc_clock.sv) at five pairs of bus and core periods. GATE=1: with the
# library's clock gates (NN_CLKGATE). Under a minute after a build of about one.
set -euo pipefail
cd "$(dirname "$0")/.."; o=$(mktemp -d); trap 'rm -rf "$o"' EXIT
g=(); if [ "${GATE:-0}" = 1 ]; then
    for s in 2 4; do sed "s/dlclkp_2/dlclkp_$s/" asic/power/dlclkp_model.v; done > "$o/dlclkp.v"
    g=(-DNN_CLKGATE "$o/dlclkp.v" asic/power/keep_buf_model.v)
fi
pids=(); i=0
for t in "25.0 8.2" "25.0 100.0" "100.0 7.9" "13.0 12.7" "20.0 20.0"; do
    set -- $t; i=$((i + 1))
    ( verilator --binary --timing -DNN_FAST_SIM -Wno-fatal -Wno-WIDTH -O2 -j 1 --Mdir "$o/$i" -GWB_PERIOD=$1 -GCORE_PERIOD=$2 \
        ${STEPS:+-GSTEPS=$STEPS} "${g[@]}" -Irtl rtl/*.sv sim/models/CF_SRAM_1024x32.v sim/tb_soc_clock.sv --top-module tb_soc_clock > "$o/$i.build" 2>&1 \
        || { grep -A4 Error "$o/$i.build"; exit 2; }
      "$o/$i/Vtb_soc_clock" +ALLOW_CROSSING > "$o/$i.log" 2>&1; echo "bus $1ns, core $2ns: $(grep -v '^- ' "$o/$i.log" | head -8)"; grep -q 'ALL TESTS PASSED' "$o/$i.log" ) & pids+=($!)
    [ $((i % 3)) != 0 ] || wait "${pids[@]}"
done
for p in "${pids[@]}"; do wait "$p"; done
