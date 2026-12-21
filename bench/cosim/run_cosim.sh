#!/usr/bin/env bash
# Golden-model co-simulation: run a program on Sail (the official RISC-V
# model) and on core_pipelined, and compare their architectural traces.
#
#   bench/cosim/run_cosim.sh [FPGA_CFG] [elf] [imem.hex] [dmem.hex]
#   (env LOAD_FMT_WB=1 builds the core with load formatting in WB)
#
# Defaults: FPGA_CFG=0 (ASIC parameter set), CoreMark. Sail stops at the
# program's last self-loop (`j <self>`) in address order, found in the
# ELF -- for CoreMark, portable_fini's loop right after the halt-word
# store (the earlier one at 0xc, after main returns, is never reached). Work files go to $COSIM_WORK (default
# /tmp/cosim_$USER).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cfg="${1:-0}"
elf="${2:-$root/sw/coremark/coremark.elf}"
imem="${3:-$root/sw/coremark/coremark.imem.hex}"
dmem="${4:-$root/sw/coremark/coremark.dmem.hex}"
# Absolute paths: the script changes directory before running.
elf=$(realpath "$elf"); imem=$(realpath "$imem"); dmem=$(realpath "$dmem")
sail="${SAIL:-$HOME/tools/riscv-sail/bin/sail_riscv_sim}"
objdump="${OBJDUMP:-$HOME/tools/riscv32-gcc/bin/riscv32-unknown-elf-objdump}"
work="${COSIM_WORK:-/tmp/cosim_$USER}"
mkdir -p "$work"

python3 "$here/make_sail_config.py" "$sail" "$work/sail.json" > /dev/null

# The halt loop: a `j` to its own address (e.g. "1e58: 0000006f j 1e58").
# riscv-arch-test programs have self_loop_pass and self_loop_fail; Sail,
# the golden model, takes the pass path. Otherwise (CoreMark), the last
# self-loop in the image.
halt_pc=$("$objdump" -t "$elf" | awk '$NF=="self_loop_pass" { sub(/^0+/, "", $1); print $1 }')
[ -n "$halt_pc" ] || halt_pc=$("$objdump" -d "$elf" | awk '$2=="0000006f" && $3=="j" { a=$1; sub(":","",a); if (a==$4) last=a } END { print last }')
[ -n "$halt_pc" ] || { echo "no self-loop found in $elf"; exit 2; }
echo "halt loop at 0x$halt_pc"

"$sail" --config "$work/sail.json" --stop-at-pc "0x$halt_pc" \
    --trace-instr --trace-gpr --trace-mem --trace-output "$work/sail_trace.txt" "$elf" \
    > "$work/sail_stdout.txt" 2>&1

cd "$here"
rm -rf "$work/obj"
verilator --binary --timing -Wno-fatal -Wno-DECLFILENAME -Wno-PINMISSING --Mdir "$work/obj" \
    -GFPGA_CFG="$cfg" -GLOAD_FMT_WB="${LOAD_FMT_WB:-0}" -GSRAM="${SRAM:-0}" -GIMEM_HEX="\"$imem\"" -GDMEM_HEX="\"$dmem\"" \
    -GREG_TRACE="\"$work/core_reg_trace.txt\"" -GSTORE_TRACE="\"$work/core_store_trace.txt\"" -GMAX_CYCLES="${MAX_CYCLES:-20000000}" \
    -I"$root/rtl" "$root"/rtl/*.sv "$root/sim/models/sky130_sram_2kbyte_1rw1r_32x512_8.v" "$here/tb_cosim_core.sv" --top-module tb_cosim_core \
    > "$work/build.log" 2>&1 || { tail -20 "$work/build.log"; exit 2; }
"$work/obj/Vtb_cosim_core" ${COSIM_PLUSARGS:-} +IMEM_HEX="$imem" +DMEM_HEX="$dmem"

python3 "$here/compare_traces.py" "$work/sail_trace.txt" \
    "$work/core_reg_trace.txt" "$work/core_store_trace.txt"
