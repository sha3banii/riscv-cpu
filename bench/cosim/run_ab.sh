#!/usr/bin/env bash
# Random programs on this tree's core and on an older, already verified one:
# the same register writes and stores, in the same order.
#   bench/cosim/run_ab.sh <old commit or tree> [programs] [first seed] [Verilator arguments for this tree]
# env CFG: "LOAD_FMT_WB SRAM FPGA_CFG" (default "1 1 0", the chip); BLOCKS; KEEP=<work directory>.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; ref=$1; n=${2:-100}; first=${3:-1}; shift $(( $# < 3 ? $# : 3 ))
o="${KEEP:-$(mktemp -d)}"; mkdir -p "$o"; [ -n "${KEEP:-}" ] || trap 'rm -rf "$o"' EXIT
set -f; cfg=(${CFG:-1 1 0}); set +f
if [ ! -d "$ref" ]; then mkdir -p "$o/ref"; git -C "$root" archive "$ref" rtl | tar -x -C "$o/ref"; ref="$o/ref"; fi
build() { local d=$1 src=$2; shift 2
  verilator --binary --timing --assert -Wno-fatal -Wno-WIDTH -O3 -j 2 --Mdir "$o/$d" "$@" \
    -GLOAD_FMT_WB="${cfg[0]}" -GSRAM="${cfg[1]}" -GFPGA_CFG="${cfg[2]}" -GMAX_CYCLES=200000 -GIMEM_HEX='""' -GDMEM_HEX='""' \
    -I"$src/rtl" "$src"/rtl/*.sv "$root/sim/models/CF_SRAM_1024x32.v" "$root/bench/cosim/tb_cosim_core.sv" \
    --top-module tb_cosim_core > "$o/$d.log" 2>&1 || { grep -A5 Error "$o/$d.log"; exit 2; }; }
[ -x "$o/old/Vtb_cosim_core" ] || build old "$ref" & build new "$root" "$@" & wait
[ -x "$o/old/Vtb_cosim_core" ] && [ -x "$o/new/Vtb_cosim_core" ] || exit 2
export RANDOM_EXT="${RANDOM_EXT-mul,div,jump}" BLOCKS="${BLOCKS:-60}" root o
one() { s=$1; w="$o/p$s"; mkdir -p "$w"; r="$o/r$s"; echo "seed $s ERROR" > "$r"
  python3 "$root/bench/random/gen_random.py" "$s" "$BLOCKS" "$w/p.S"
  riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -nostdlib -nostartfiles -T "$root/bench/random/link.ld" -o "$w/p.elf" "$w/p.S" 2> /dev/null
  for k in "i .text" "d .data"; do set -- $k
    riscv64-unknown-elf-objcopy -O binary -j "$2" "$w/p.elf" "$w/$1.bin"
    python3 -c "
import sys,struct;d=open(sys.argv[1],'rb').read();d+=bytes(-len(d)%4)
assert len(d)<=16384,'program too long';print('\n'.join('%08x'%x for x in struct.unpack('<%dI'%(len(d)//4),d)))" "$w/$1.bin" > "$w/$1.hex" || { echo "seed $s TOOLONG" > "$r"; rm -r "$w"; return; }
  done
  for v in old new; do "$o/$v/Vtb_cosim_core" +IMEM_HEX="$w/i.hex" +DMEM_HEX="$w/d.hex" +REG_TRACE="$w/$v.r" +STORE_TRACE="$w/$v.s" > "$w/$v.log" 2>&1 || true; done
  res=DIFFER; cmp -s "$w/old.r" "$w/new.r" && cmp -s "$w/old.s" "$w/new.s" && grep -q halted "$w/old.log" && grep -q halted "$w/new.log" &&
    ! grep -q 'Error\|rror:' "$w/new.log" && res=MATCH
  echo "seed $s $res $(cat "$w/new.r" "$w/new.s" | wc -l) $(sed -n 's/.*at cycle //p' "$w/old.log") $(sed -n 's/.*at cycle //p' "$w/new.log")" > "$r"
  [ $res = DIFFER ] && [ -n "${KEEP:-}" ] || rm -r "$w"; }
export -f one; rm -f "$o"/r[0-9]*
seq "$first" $((first + n - 1)) | xargs -P 3 -I{} bash -c 'one {}'
cat "$o"/r[0-9]* | awk '$3=="MATCH"{m++; e+=$4; a+=$5; b+=$6} $3=="TOOLONG"{t++} $3!="MATCH"&&$3!="TOOLONG"{d++; if(d<6)print}
  END{printf "%d match, %d differ, %d skipped (over 16KB); %d writes and stores; cycles %d -> %d\n", m, d, t, e, a, b; exit (d>0||m==0)}'
