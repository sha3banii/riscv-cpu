#!/usr/bin/env bash
# soc{0,1}.v (synth.sh) -> soc{0,1}b.v with buffer trees and a clock tree (A=0 or 1: only that one)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../../build/power"; y="${YOSYS:-yowasp-yosys}"
for a in ${A:-0 1}; do (
  $y -q -p "read_verilog ../../asic/cf_sram/CF_SRAM_1024x32_blackbox.v soc$a.v; read_liberty -lib -ignore_miss_func sky130_fd_sc_hd__tt_025C_1v80.lib; hierarchy -top riscv_soc; write_json soc$a.json"
  python3 "$here/buffer.py" sky130_fd_sc_hd__tt_025C_1v80.lib CF_SRAM_1024x32_tt_180V_25C.lib soc$a.json soc${a}b.json
  $y -q -p "read_json soc${a}b.json; write_verilog -noattr -noexpr -nohex soc${a}b.v; tee -q -o stat${a}b.txt stat -liberty sky130_fd_sc_hd__tt_025C_1v80.lib"
  grep 'area for.*riscv_soc' stat${a}b.txt ) & done; wait
