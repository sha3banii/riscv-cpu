#!/usr/bin/env bash
# Golden-model co-simulation sweep over the riscv-arch-test ELFs: each
# program runs on Sail and on core_pipelined (one Verilator build), and
# their architectural traces are compared.
#
#   bench/cosim/run_cosim_arch.sh [FPGA_CFG] [elfs_dir]
#   (env LOAD_FMT_WB=1 builds the core with load formatting in WB)
#
# For programs with other section names (e.g. bench/random's plain .text/
# .data), set IMEM_SECTIONS=.text DMEM_SECTIONS=.data.
#
# Expected by design (arch-test): the five Misalign-{lh,lhu,lw,sh,sw}-00 tests
# diverge -- this core does not perform word-crossing misaligned
# accesses (see CLAUDE.md), while Sail's default configuration does.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
rtl="${RTL_DIR:-$root/rtl}"   # override for mutation testing
cfg="${1:-0}"
elfs_dir="${2:-$HOME/tools/riscv-arch-test/work/riscv-cpu-rv32i/elfs}"
sail="${SAIL:-$HOME/tools/riscv-sail/bin/sail_riscv_sim}"
objdump="${OBJDUMP:-$HOME/tools/riscv32-gcc/bin/riscv32-unknown-elf-objdump}"
work="${COSIM_WORK:-/tmp/cosim_$USER}/arch_cfg$cfg"
mkdir -p "$work"

python3 "$here/make_sail_config.py" "$sail" "$work/sail.json" > /dev/null
cd "$here"
verilator --binary --timing -Wno-fatal -Wno-DECLFILENAME -Wno-PINMISSING --Mdir "$work/obj" \
    -GFPGA_CFG="$cfg" -GLOAD_FMT_WB="${LOAD_FMT_WB:-0}" -GSRAM="${SRAM:-0}" -GIMEM_HEX='""' -GDMEM_HEX='""' \
    -I"$rtl" "$rtl"/*.sv "$root/sim/models/sky130_sram_2kbyte_1rw1r_32x512_8.v" "$here/tb_cosim_core.sv" --top-module tb_cosim_core \
    > "$work/build.log" 2>&1 || { tail -20 "$work/build.log"; exit 2; }

match=0; diverge=0
: > "$work/summary.txt"
for elf in $(find "$elfs_dir" -iname "*.elf" | sort); do
  name=$(basename "$elf" .elf)
  python3 "$root/riscv-arch-test-config/elf_to_hex.py" "$elf" "$work/$name.imem.hex" "$work/$name.dmem.hex" \
      ${IMEM_SECTIONS:+"$IMEM_SECTIONS" "$DMEM_SECTIONS"} > /dev/null
  # riscv-arch-test programs have self_loop_pass and self_loop_fail; Sail,
  # the golden model, takes the pass path. Otherwise (CoreMark), the last
  # self-loop in the image.
  # SRAM=1 simulates the chip's 12KB/16KB memories: a program that can't
  # fit is skipped (many arch tests have 20KB+ of code or data).
  if [ "${SRAM:-0}" = 1 ] && { [ "$(wc -l < "$work/$name.imem.hex")" -gt 3072 ] || [ "$(wc -l < "$work/$name.dmem.hex")" -gt 4096 ]; }; then
    echo "SKIP     $name  (larger than the 12KB instruction or 16KB data memory)" | tee -a "$work/summary.txt"; continue
  fi
  halt_pc=$("$objdump" -t "$elf" | awk '$NF=="self_loop_pass" { sub(/^0+/, "", $1); print $1 }')
  [ -n "$halt_pc" ] || halt_pc=$("$objdump" -d "$elf" | awk '$2=="0000006f" && $3=="j" { a=$1; sub(":","",a); if (a==$4) last=a } END { print last }')
  "$sail" --config "$work/sail.json" --stop-at-pc "0x$halt_pc" --inst-limit 2000000 \
      --trace-instr --trace-gpr --trace-mem --trace-output "$work/$name.sail.txt" "$elf" > /dev/null 2>&1 || true
  "$work/obj/Vtb_cosim_core" +IMEM_HEX="$work/$name.imem.hex" +DMEM_HEX="$work/$name.dmem.hex" \
      +REG_TRACE="$work/$name.core_reg.txt" +STORE_TRACE="$work/$name.core_store.txt" > /dev/null
  if out=$(python3 "$here/compare_traces.py" "$work/$name.sail.txt" "$work/$name.core_reg.txt" "$work/$name.core_store.txt"); then
    echo "MATCH    $name  ($(echo "$out" | tr '\n' ' '))" | tee -a "$work/summary.txt"; match=$((match+1))
  else
    echo "DIVERGE  $name" | tee -a "$work/summary.txt"; echo "$out" | sed 's/^/    /' | tee -a "$work/summary.txt"; diverge=$((diverge+1))
  fi
  rm -f "$work/$name.sail.txt"
done
echo "=== co-simulation (FPGA_CFG=$cfg): $match match, $diverge diverge ==="
