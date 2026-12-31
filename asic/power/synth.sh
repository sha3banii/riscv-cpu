#!/usr/bin/env bash
# The chip's user design (riscv_soc) on sky130_fd_sc_hd, without (ACCEL=0) and
# with (1) the accelerator: build/power/soc{0,1}.v and cell areas.
# Needs in build/power: sky130_fd_sc_hd__tt_025C_1v80.lib, and a Yosys that
# reads ks_adder.sv (YOSYS, default yowasp-yosys from PyPI).
# A: only this one (0 or 1; 2: the accelerator with 4KB + 64KB of memory). DEFS: Verilog defines; default the accelerator's clock gates (DEFS= for none).
set -euo pipefail
cd "$(dirname "$0")/../../sim"          # imem's default $readmemh path is relative to sim/
o=../build/power; lib=$o/sky130_fd_sc_hd__tt_025C_1v80.lib; y="${YOSYS:-yowasp-yosys}"
src=$(python3 - <<'P'
import json
c = json.load(open('../asic/caravel_wrapper/config.json'))
print(' '.join('../' + f[len('dir::../../'):] for f in c['VERILOG_FILES'] if '/rtl/' in f and 'user_project' not in f and 'nn_' not in f))
P
)
for a in ${A:-0 1}; do
set="-set ACCEL $a"; [ $a != 2 ] || set="-set ACCEL 1 -set IMEM_BANKS 1 -set DMEM_BANKS 16"
cat > $o/syn$a.ys <<Y
read_liberty -lib -ignore_miss_func $lib
read_verilog -sv -DSYNTHESIS ${DEFS--DNN_CLKGATE} $src ../rtl/nn_cells.sv ../rtl/nn_accel.sv ../rtl/nn_accel_port.sv ../asic/cf_sram/CF_SRAM_1024x32_blackbox.v
chparam $set riscv_soc
synth -top riscv_soc -flatten
dfflibmap -liberty $lib
abc -D 8000 -liberty $lib -dont_use *lpflow* -dont_use *probe*
setundef -zero
hilomap -hicell sky130_fd_sc_hd__conb_1 HI -locell sky130_fd_sc_hd__conb_1 LO
opt_clean -purge
tee -q -o $o/stat$a.txt stat -liberty $lib
write_verilog -noattr -noexpr -nohex $o/soc$a.v
Y
$y -q $o/syn$a.ys > $o/syn$a.log 2>&1 & done; wait
grep -H ERROR $o/syn?.log || true
grep -H 'Chip area for top\|Chip area for module .\\riscv_soc' $o/stat?.txt
