#!/usr/bin/env bash
# Gate-level simulation of the ASIC top: synthesize asic_core_pipelined_top
# with <prog.S> as its built-in instruction ROM (OpenLane's own
# Yosys.Synthesis step, reusing <run>'s synthesis config and input state),
# turn the netlist's sky130 cells into plain logic from their liberty
# functions (Verilator can't run the PDK's UDP cell models), and run it in
# lockstep with the RTL (tb_gls.sv).
#
#   bench/gls/run_gls.sh <openlane run dir> [prog.S] [cycles]
#     defaults: m_ext_check.S (all 8 M ops incl. special cases), 80000
#   GLS_SELFTEST=1: delay the netlist's reset two cycles; must FAIL.
#
# The program must fit the ASIC top's 256-word instruction memory.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
run="$(cd "$1" && pwd)"
prog="$(cd "$(dirname "${2:-$here/m_ext_check.S}")" && pwd)/$(basename "${2:-$here/m_ext_check.S}")"
ncyc="${3:-80000}"
work="${GLS_WORK:-$run/gls}"
rm -rf "$work"; mkdir -p "$work/rtl"
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)
lib="$pdk/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
sram="$repo/asic/dmem_sram/macro/sky130_sram_1kbyte_1rw1r_32x256_8.v"

# 1. Program image.
~/tools/riscv32-gcc/bin/riscv32-unknown-elf-gcc -march=rv32im -mabi=ilp32 -nostdlib -nostartfiles \
    -T "$repo/bench/random/link.ld" -o "$work/prog.elf" "$prog"
python3 "$repo/riscv-arch-test-config/elf_to_hex.py" "$work/prog.elf" "$work/prog.imem.hex" "$work/prog.dmem.hex" \
    .text .data > /dev/null
n=$(wc -l < "$work/prog.imem.hex")
[ "$n" -le 256 ] || { echo "program is $n words; the ASIC imem holds 256"; exit 1; }

# 2. The top with that ROM; synthesis with the run's own configuration.
sed "s#\"[^\"]*\.hex\"#\"$work/prog.imem.hex\"#" "$repo/rtl/asic_core_pipelined_top.sv" > "$work/rtl/asic_core_pipelined_top.sv"
syn=$(ls -d "$run"/*-yosys-synthesis | head -1)
python3 - "$syn/config.json" "$work" "$repo/rtl" <<'PY'
import json, sys, os
cfg, work, rtl = sys.argv[1:4]
c = json.load(open(cfg))
# The run's config names the repo's files by absolute path, so it already
# uses the current RTL; only the top is swapped for the program-specific one.
c["VERILOG_FILES"] = [work + "/rtl/asic_core_pipelined_top.sv" if v.endswith("asic_core_pipelined_top.sv")
                      else v for v in c["VERILOG_FILES"]]
json.dump(c, open(work + "/synth_cfg.json", "w"), indent=2)
PY
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
(cd ~/tools/openlane2 && nix-shell --run "python3 -m openlane.steps run --id Yosys.Synthesis \
    -c $work/synth_cfg.json -i $syn/state_in.json -o $work/synth" > "$work/synth.log" 2>&1)

# 3. Cells -> logic (liberty functions), flattened.
cat > "$work/conv.ys" <<YS
read_liberty -ignore_miss_func -overwrite $lib
read_verilog $work/synth/asic_core_pipelined_top.nl.v
hierarchy -top asic_core_pipelined_top
flatten
opt_clean
write_verilog -noattr $work/gate.v
YS
(cd ~/tools/openlane2 && nix-shell --run "yosys -q -s $work/conv.ys" > "$work/conv.log" 2>&1)
sed 's/^module asic_core_pipelined_top(/module asic_core_pipelined_top_gate(/' "$work/gate.v" > "$work/gate_r.v"

# 4. Lockstep.
rst=rst_n; [ "${GLS_SELFTEST:-0}" = 1 ] && rst=rst_d2
rtl_files=$(ls "$repo"/rtl/*.sv | grep -vE "/core\.sv$|fpga_top|asic_core_pipelined_top\.sv")
(cd "$work" && verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -DNCYC="$ncyc" -DGATE_RST="$rst" \
    --x-initial 0 --Mdir obj -I"$repo/rtl" $rtl_files "$work/rtl/asic_core_pipelined_top.sv" "$sram" \
    gate_r.v "$here/tb_gls.sv" --top-module tb_gls -j 8 > build.log 2>&1)
"$work/obj/Vtb_gls" | grep -vE "^ *[0-9]+ (Reading|Writing) "
