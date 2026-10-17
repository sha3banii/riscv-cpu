#!/usr/bin/env bash
# Runs every generated riscv-arch-test ELF (rv32i/I and rv32i/Misalign,
# 44 total as of 2026-10-17) through tb_riscv_arch_test.sv's one
# compiled binary, converting each ELF to hex on the fly via
# elf_to_hex.py. Prints a PASS/FAIL/TIMEOUT summary table.
#
# Usage: ./run_arch_test_sweep.sh [elfs_dir]
#   elfs_dir defaults to ~/tools/riscv-arch-test/work/riscv-cpu-rv32i/elfs
set -euo pipefail
cd "$(dirname "$0")"

export PATH="$HOME/tools/riscv32-gcc/bin:$PATH"

ELFS_DIR="${1:-$HOME/tools/riscv-arch-test/work/riscv-cpu-rv32i/elfs}"
SWEEP_DIR="progs/arch_test_sweep"
mkdir -p "$SWEEP_DIR"

echo "Building tb_riscv_arch_test..."
verilator --binary --timing --trace -Wall -Wno-DECLFILENAME -Wno-PINMISSING \
  -I../rtl ../rtl/*.sv tb_riscv_arch_test.sv --top-module tb_riscv_arch_test \
  >/tmp/arch_test_sweep_build.log 2>&1 || { cat /tmp/arch_test_sweep_build.log; exit 1; }

BIN=./obj_dir/Vtb_riscv_arch_test
RESULTS_FILE="$SWEEP_DIR/results.txt"
: > "$RESULTS_FILE"

mapfile -t ELFS < <(find "$ELFS_DIR" -iname "*.elf" | sort)
echo "Found ${#ELFS[@]} ELFs."

for elf in "${ELFS[@]}"; do
  name=$(basename "$elf" .elf)
  imem_hex="$SWEEP_DIR/$name.imem.hex"
  dmem_hex="$SWEEP_DIR/$name.dmem.hex"
  python3 ../riscv-arch-test-config/elf_to_hex.py "$elf" "$imem_hex" "$dmem_hex" >/dev/null
  rm -f "$imem_hex.bin" "$dmem_hex.bin"
  line=$("$BIN" +IMEM_HEX="$imem_hex" +DMEM_HEX="$dmem_hex" +TEST_NAME="$name" 2>/dev/null | grep "^RESULT ")
  echo "$line" | tee -a "$RESULTS_FILE"
done

echo ""
echo "=== Summary ==="
total=${#ELFS[@]}
pass=$(grep -c " PASS " "$RESULTS_FILE" || true)
fail=$(grep -c " FAIL " "$RESULTS_FILE" || true)
timeout=$(grep -c " TIMEOUT " "$RESULTS_FILE" || true)
echo "PASS: $pass / $total"
echo "FAIL: $fail / $total"
echo "TIMEOUT: $timeout / $total"
if [ "$fail" -gt 0 ] || [ "$timeout" -gt 0 ]; then
  echo ""
  echo "Non-passing tests:"
  grep -vE " PASS " "$RESULTS_FILE" || true
fi
