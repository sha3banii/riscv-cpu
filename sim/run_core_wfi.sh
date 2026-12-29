#!/usr/bin/env bash
# WFI in random programs (tb_core_wfi.sv): run_core_wfi.sh [programs] [Verilator arguments]
# bench/random's generator with mul and div, and a WFI put in at random before
# one line in six -- so also behind branches, loads, divides, calls and returns.
# GATED=1: with the clock gates of the ASIC (NN_CLKGATE), and against the build
# without them (same register writes, stores and cycles).
set -euo pipefail
cd "$(dirname "$0")/.."; n=${1:-60}; shift || true
o=$(mktemp -d); trap 'rm -rf "$o"' EXIT
build() { local d=$1; shift
verilator --binary --timing --assert -Wno-fatal -Wno-WIDTH -O3 -j 4 --Mdir "$o/$d" "$@" -Irtl rtl/*.sv \
    sim/models/CF_SRAM_1024x32.v sim/tb_core_wfi.sv --top-module tb_core_wfi > "$o/build.log" 2>&1 || { grep -A5 Error "$o/build.log"; exit 2; }; }
export GATED="${GATED:-0}"; build obj "$@"
if [ "$GATED" = 1 ]; then
    for s in 2 4; do sed "s/dlclkp_2/dlclkp_$s/" asic/power/dlclkp_model.v; done > "$o/dlclkp.v"
    build objg -DNN_CLKGATE "$o/dlclkp.v" asic/power/keep_buf_model.v "$@"
fi
one() {
  s=$1; o=$2; w="$o/$s"; mkdir -p "$w"
  RANDOM_EXT=mul,div python3 bench/random/gen_random.py "$s" 110 "$w/p.S"
  python3 - "$w/p.S" "$s" <<'P'
import random, sys
r = random.Random(int(sys.argv[2])); out = []; code = False
for l in open(sys.argv[1]):
    if '.section .data' in l: code = False
    if code and 'self_loop' not in l and r.random() < 1/6: out += ['wfi\n'] * r.choice([1, 1, 1, 2])
    out.append(l)
    if l.startswith('li x15'): code = True
open(sys.argv[1], 'w').writelines(out)
P
  riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -nostdlib -nostartfiles -T bench/random/link.ld -o "$w/p.elf" "$w/p.S" 2> /dev/null
  for k in "i .text" "d .data"; do set -- $k
    riscv64-unknown-elf-objcopy -O binary -j "$2" "$w/p.elf" "$w/$1.bin"
    python3 -c "
import sys,struct;d=open(sys.argv[1],'rb').read();d+=bytes(-len(d)%4)
assert len(d)<=16384;print('\n'.join('%08x'%x for x in struct.unpack('<%dI'%(len(d)//4),d)))" "$w/$1.bin" > "$w/$1.hex"
  done
  "$o/obj/Vtb_core_wfi" +seed="$s" +dir="$w" > "$w/log" 2>&1 || true
  if [ "$GATED" = 1 ]; then
    mv "$w/log" "$w/plain"; "$o/objg/Vtb_core_wfi" +seed="$s" +dir="$w" > "$w/log" 2>&1 || true
    [ "$(grep ^reference "$w/plain")" = "$(grep ^reference "$w/log")" ] || { sed -i 's/ALL TESTS PASSED//' "$w/log"; echo "FAIL: gated and plain builds differ" >> "$w/log"; }
  fi
}
export -f one
seq "$n" | xargs -P 4 -I{} bash -c 'one {} '"$o"
p=$({ grep -l 'ALL TESTS PASSED' "$o"/*/log || true; } | wc -l)
grep -h 'FAIL\|rror' "$o"/*/log | head -5 || true
grep -h '^seed' "$o"/*/log | awk '{e+=$3; s+=$5; a+=$7; c+=$9} END{print e " register writes and stores, " s " sleeps, " a " of " c " cycles asleep"}'
echo "$p of $n programs passed"; [ "$p" = "$n" ]
