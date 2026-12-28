#!/usr/bin/env bash
# fpga_top_kws in simulation, with the FPGA's versions of the leaf modules: sim.sh <dir with imem.hex, dmem.hex>
set -euo pipefail
cd "$(dirname "$0")/.."; o="$(cd "$1" && pwd)"
python3 fpga/split_hex.py "$o/imem.hex" 4; python3 fpga/split_hex.py "$o/dmem.hex" 12 wide
verilator --binary --timing -DNN_FPGA -Wno-fatal -Wno-WIDTH -O3 -j 2 --Mdir "$o/sim" -GIMEM_HEX="\"$o/imem.hex\"" -GDMEM_HEX="\"$o/dmem.hex\"" \
    -Irtl rtl/*.sv sim/tb_fpga_top_kws.sv --top-module tb_fpga_top_kws > "$o/sim.log" 2>&1 || { grep -A4 Error "$o/sim.log"; exit 2; }
"$o/sim/Vtb_fpga_top_kws" | tee "$o/sim.txt"; grep -q "ALL TESTS PASSED" "$o/sim.txt"
