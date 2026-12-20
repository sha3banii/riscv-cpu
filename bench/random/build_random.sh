#!/usr/bin/env bash
# Generate and build random co-simulation programs.
#   bench/random/build_random.sh <first_seed> <count> <n_blocks> <out_dir>
# Writes <out_dir>/rand_<seed>.elf (plus .S); run_cosim_arch.sh then takes
# <out_dir> as its ELF directory. Env: MARCH (default rv32i) and RANDOM_EXT
# (e.g. "mul", passed to gen_random.py; needs MARCH=rv32im).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
first=$1; count=$2; blocks=$3; out=$4
gcc="${RISCV_GCC:-$HOME/tools/riscv32-gcc/bin/riscv32-unknown-elf-gcc}"
mkdir -p "$out"
for ((s = first; s < first + count; s++)); do
  python3 "$here/gen_random.py" "$s" "$blocks" "$out/rand_$s.S"
  "$gcc" -march="${MARCH:-rv32i}" -mabi=ilp32 -nostdlib -nostartfiles -T "$here/link.ld" \
      -o "$out/rand_$s.elf" "$out/rand_$s.S"
done
echo "built $count programs in $out"
