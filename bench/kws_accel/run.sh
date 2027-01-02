#!/usr/bin/env bash
# docs/nn_accel.md. Build and time keyword spotting: run.sh <cpu|cpu_tuned|accel> [n vectors | records.bin]
# records.bin: real clips with TFLite's outputs, from ../kws/accuracy.py; JOBS=4 splits them over 4 simulations at the same time.
# run.sh soc: the accelerated program on the whole user design, over Wishbone
# (env OPT: compiler level, default -O2; CDEFS=-DPOLL: poll, no sleep; OUT: work directory; HW_ACCEL=0/1:
# accelerator in the RTL, default only for `accel`.)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$here/../.."
mode="${1:-accel}"; n="${2:-1}"; opt="${OPT:--O2}"
o="${OUT:-$(mktemp -d)}"; mkdir -p "$o"
[ -n "${OUT:-}" ] || trap 'rm -rf "$o"' EXIT
flags=(); tb=tb_kws_accel; if [ "$mode" = soc ]; then mode=accel; flags=(-DSELFTEST); tb=tb_kws_soc; fi
ld="$root/sw/coremark/link.ld"; mbox=0xF000
if [ "$mode" = accel ]; then ld="$here/link_accel.ld"; mbox=0x7C00; fi
hw="${HW_ACCEL:-$([ "$mode" = accel ] && echo 1 || echo 0)}"
python3 "$here/make_model.py" "${KWS_MODEL:-$here/../kws/kws_model.h}" "$o/kws_accel_model.h"
if [ -f "$n" ]; then
    rec="$n"; n=$(($(stat -c %s "$rec") / 502)); [ "$n" -gt 0 ] && [ $((n * 502)) = "$(stat -c %s "$rec")" ] || { echo "not whole records"; exit 2; }
    if [ "${JOBS:-1}" -gt 1 ]; then
        rm -f "$o"/part?; split -d -a 1 -b $(((n + JOBS - 1) / JOBS * 502)) "$rec" "$o/part"; pids=(); bad=0
        for p in "$o"/part?; do JOBS=1 OUT="$p.d" "$0" "$mode" "$p" > "$p.txt" 2>&1 & pids+=($!); done
        for p in "${pids[@]}"; do wait "$p" || bad=1; done
        grep -hE "inferences,|FAIL|rror" "$o"/part?.txt || true
        ran="$(awk '/ inferences, 0 of / {s += $1} END {print s + 0}' "$o"/part?.txt)"; echo "$ran of $n clips with all outputs right"
        [ $bad = 0 ] && [ "$ran" = "$n" ] && echo "ALL TESTS PASSED"; exit
    fi
    od -An -v -tx1 -w1 "$rec" | tr -d ' ' > "$o/vectors.hex"
else
    gcc -O2 -w "$here/make_vectors.c" -o "$o/mkvec"; "$o/mkvec" "$n" > "$o/vectors.hex"
fi
riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 $opt -w -nostdlib -nostartfiles -ffreestanding \
    -ffunction-sections -fdata-sections -Wl,--gc-sections -D"${mode^^}" "${flags[@]}" ${CDEFS:-} ${KWS_MODEL:+-DKWS_MODEL="\"$KWS_MODEL\""} -I"$o" \
    -DMBOX=$mbox -T "$ld" "$root/sw/coremark/crt0.S" "$here/kws_bench.c" -lgcc -o "$o/kws.elf"
riscv64-unknown-elf-size "$o/kws.elf" | tail -1 | awk '{print "  code+const " $1 ", data " $2 ", bss " $3}'
hex() { python3 -c "
import sys,struct;d=open(sys.argv[1],'rb').read();d+=bytes(-len(d)%4)
print('\n'.join('%08x'%w for w in struct.unpack('<%dI'%(len(d)//4),d)))" "$1" > "$2"; }
riscv64-unknown-elf-objcopy -O binary -j .text "$o/kws.elf" "$o/i.bin"; hex "$o/i.bin" "$o/imem.hex"
riscv64-unknown-elf-objcopy -O binary -R .text "$o/kws.elf" "$o/d.bin"; hex "$o/d.bin" "$o/dmem.hex"
[ "$(wc -l < "$o/imem.hex")" -le 4096 ] || { echo "code exceeds 16KB"; exit 2; }
[ -z "${BUILD:-}" ] || exit 0        # only the program (sw/bringup)
if [ $tb = tb_kws_soc ]; then par=(-GIWORDS="$(wc -l < "$o/imem.hex")" -GDWORDS="$(wc -l < "$o/dmem.hex")")
else par=(-GACCEL="$hw" -GMBOX=$((mbox)) -GNVEC="$n" -GVEC_HEX="\"$o/vectors.hex\""); fi
verilator --binary --timing -DNN_FAST_SIM ${VDEFS:-} -Wno-fatal -Wno-WIDTH -O3 -CFLAGS -O2 -j 2 --Mdir "$o/obj" \
    -GIMEM_HEX="\"$o/imem.hex\"" -GDMEM_HEX="\"$o/dmem.hex\"" "${par[@]}" \
    -I"$root/rtl" "$root"/rtl/*.sv "$root/sim/models/CF_SRAM_1024x32.v" "$here/$tb.sv" \
    --top-module $tb > "$o/build.log" 2>&1 || { grep -A4 Error "$o/build.log"; exit 2; }
"$o/obj/V$tb" | tee "$o/result.txt"
grep -q 'ALL TESTS PASSED' "$o/result.txt"
