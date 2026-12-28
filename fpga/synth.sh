#!/usr/bin/env bash
# Yosys: fpga_top_kws to an Artix-7 netlist: synth.sh <out dir with imem.hex, dmem.hex> [CLK_MULT] [CLK_DIV8]
set -euo pipefail
cd "$(dirname "$0")/.."; o=$1; mult=${2:-10}; div=${3:-80}
python3 fpga/split_hex.py "$o/imem.hex" 4; python3 fpga/split_hex.py "$o/dmem.hex" 12 wide
src=$(ls rtl/*.sv | grep -vE '/(asic_|fpga_top\.|fpga_top_pipelined|riscv_soc|user_project|core\.|dmem_sram|imem\.)')
${YOSYS:-yowasp-yosys} -q -l "$o/synth.log" -p "
read_verilog -sv -defer -D NN_FPGA -D SYNTHESIS $(echo $src)
chparam -set IMEM_HEX \"$o/imem.hex\" -set DMEM_HEX \"$o/dmem.hex\" -set CLK_MULT $mult -set CLK_DIV8 $div fpga_top_kws
synth_xilinx -flatten -abc9 -arch xc7 -top fpga_top_kws ${SYNTH_ARGS:-}
write_json $o/kws.json
tee -o $o/stat.txt stat -tech xilinx"
