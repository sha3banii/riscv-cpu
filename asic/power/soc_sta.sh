#!/usr/bin/env bash
# Pre-layout timing of the whole user design (riscv_soc: core, memories and,
# with A=1, the accelerator), as unit_sta.sh:   soc_sta.sh <name> [A]
# PARAMS="-set IMEM_BANKS 1 -set DMEM_BANKS 16": other memory sizes.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; n=$1; a=${2:-1}
src=$(python3 -c "
import json
c = json.load(open('asic/caravel_wrapper/config.json'))
print(' '.join(f[len('dir::../../'):] for f in c['VERILOG_FILES'] if '/rtl/' in f and 'user_project' not in f and 'nn_' not in f))")
export CK=core_clk_i SRAM=1 DEFS="${DEFS--DNN_CLKGATE}" CHPARAM="chparam -set ACCEL $a ${PARAMS:-} riscv_soc" D=${D:-5000}
export XSDC='create_clock -name wb -period 40 [get_ports wb_clk_i]
set_clock_groups -asynchronous -group clk -group wb'
exec "$here/unit_sta.sh" riscv_soc "$n" $src rtl/nn_cells.sv rtl/nn_accel.sv rtl/nn_accel_port.sv asic/cf_sram/CF_SRAM_1024x32_blackbox.v
