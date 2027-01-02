#!/usr/bin/env bash
# Full-chip simulation of our user design inside Caravel: Caravel's RTL with
# its management core running our firmware (sw/caravel_fw/run_program.c),
# with Caravel's cocotb flow (Icarus Verilog in the efabless/dv:cocotb
# Docker image).
#
#   bench/caravel/run_caravel_test.sh setup        # once: clone, venv, project
#   bench/caravel/run_caravel_test.sh <test> [tag]  # e.g. soc_smoke
#
# The environment lives in $CARAVEL_ENV (default ~/tools/caravel_env):
#   caravel/, caravel_mgmt_soc_litex/  efabless repositories (shallow)
#   venv-cocotb/                       caravel-cocotb (Python from Nix:
#                                      Ubuntu's python3 lacks venv here)
#   proj/                              a copy of caravel_user_project with our
#                                      design as one sv2v-converted file
# Each run regenerates proj/verilog/rtl/riscv_soc_sv2v.v from rtl/ (Icarus
# doesn't take all of our SystemVerilog) and the test's program image.
# Without Docker: NATIVE=1 (both steps) uses this machine's Icarus Verilog (12) and
# riscv32-unknown-elf-gcc (in ~/tools/riscv32-gcc/bin) and python3's own venv; PDK_ROOT: the folder with
# sky130A; SV2V: sv2v's path. A test folder without a .S is the keyword-spotting program
# (bench/kws_accel, on the design with the accelerator); INPUTS: how many of its 4 inputs it classifies.
# vww: visual wake words (bench/vww) with 4KB + 64KB of memory; VWW: the .tflite file, IMAGES: as bench/vww/run.sh.
# bringup: the board's first-test program (sw/bringup), shortened; FAULT=1: with a planted fault. PART=vww, speed or power: the
# parts left out of that, with the text over the UART.
# gates: soc_smoke and one keyword-spotting inference in 2ms of simulated time, for GL=1.
# GL=1 NETLIST=<our final netlist with supplies, *.pnl.v>: gates instead of RTL, for our design and for all of Caravel
# (its management core too), with the sky130 cells' own models and no wire delays; SEED: our power-up values.
# Needs, unless NATIVE=1, Docker access (the user in the docker group; `sg docker` covers a
# shell started before that).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
env_dir="${CARAVEL_ENV:-$HOME/tools/caravel_env}"
proj="$env_dir/proj"
[ -n "${NATIVE:-}${SV2V:-}" ] || . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh

if [ "${1:-}" = setup ]; then
  mkdir -p "$env_dir"; cd "$env_dir"
  for r in caravel caravel_mgmt_soc_litex caravel_user_project; do
    [ -d "$r" ] || [ "$r" = caravel_user_project -a -d proj ] || git clone -q --depth 1 "https://github.com/efabless/$r.git" "$r"
  done
  [ -d proj ] || { mv caravel_user_project proj; rm -rf proj/.git; }
  rm -f proj/verilog/rtl/user_project_wrapper.v proj/verilog/rtl/user_proj_example.v
  cat > proj/verilog/includes/includes.rtl.caravel_user_project <<'EOF'
# riscv-cpu user design: sv2v-converted RTL (rtl/*.sv -> riscv_soc_sv2v.v).
-v $(USER_PROJECT_VERILOG)/rtl/riscv_soc_sv2v.v
-v $(USER_PROJECT_VERILOG)/rtl/CF_SRAM_1024x32.v
EOF
  pdk_root="${PDK_ROOT:-$(dirname "$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)")}"
  cat > proj/verilog/dv/cocotb/design_info.yaml <<EOF
CARAVEL_ROOT: $env_dir/caravel
MCW_ROOT: $env_dir/caravel_mgmt_soc_litex
PDK: sky130A
PDK_ROOT: $pdk_root
USER_PROJECT_ROOT: $proj
caravan: false
clk: 25
emailto:
- null
EOF
  if [ -n "${NATIVE:-}" ]; then
    [ -d venv-cocotb ] || { python3 -m venv venv-cocotb; ./venv-cocotb/bin/pip install -q caravel-cocotb; }
    # The flow only calls `docker run <options> <image> sh -ec <command>`: run the command here.
    mkdir -p native
    cat > native/docker <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ] && [ "$1" != efabless/dv:cocotb ]; do
  [ "$1" = -e ] && { [[ "$2" == DISPLAY=* ]] || export "$2"; shift; }; shift; done
shift; [ $# -gt 0 ] || exit 0
c="${3//\/opt\/riscv\/bin/$HOME/tools/riscv32-gcc/bin}"
exec bash -ec "$c"
EOF
    chmod +x native/docker; echo "setup done in $env_dir"; exit 0
  fi
  [ -d venv-cocotb ] || { nix-shell -p python312 --run "python3 -m venv venv-cocotb"; \
    ./venv-cocotb/bin/python3 -m pip install -q --upgrade pip caravel-cocotb; }
  sg docker -c "docker pull efabless/dv:cocotb"
  echo "setup done in $env_dir"
  exit 0
fi

test="${1:?usage: run_caravel_test.sh setup | <test> [tag]}"
tag="${2:-$test}"
src="$here/$test"
PATH="$HOME/tools/riscv32-gcc/bin:$PATH"

exec 9> "$env_dir/build.lock"; flock 9     # runs share the build folders: one at a time until it simulates
sim=RTL; proj_gl="$proj/verilog/gl"
if [ -n "${GL:-}" ]; then
# 1. The gate netlists.
sim=GL
python3 "$here/gl_netlists.py" "${NETLIST:?the final netlist with supplies}" "$env_dir/caravel/verilog/gl/caravel_core.v" "$env_dir/caravel_mgmt_soc_litex/verilog/gl" \
    "$repo/asic/caravel_wrapper/user_defines.v" "$proj_gl"
# Our SRAM model, with the supply pins the layout's netlist connects.
sed 's/^    input             vpwrac, vpwrpc$/    input             vpwrac, vpwrpc, vpwrm, vpwra, vpwrp, vgnd, vpb, vnb/; s/|| !vpwrac/|| !vpwra || !vpwrp || vgnd || !vpwrac/
s/^  reg \[31:0\] mem .*$/&\n  integer k, seed = '"${SEED:-1}"'; initial begin #0; for (k = 0; k < 1024; k = k + 1) mem[k] = $urandom(seed); DO = $urandom(seed); end/' \
    "$repo/sim/models/CF_SRAM_1024x32.v" > "$proj_gl/CF_SRAM_1024x32.v"
printf -- '-v $(USER_PROJECT_VERILOG)/gl/%s.v\n' user_project_wrapper CF_SRAM_1024x32 caravel_core \
    > "$proj/verilog/includes/includes.gl.caravel_user_project"
sed -i 's|\$(VERILOG_PATH)/gl/RAM|$(USER_PROJECT_VERILOG)/gl/RAM|' "$env_dir/caravel_mgmt_soc_litex/verilog/includes/includes.gl.caravel"
else
# 1. Our design as one plain-Verilog file (the ASIC flow's file list).
# NN_FAST_SIM: Icarus can't elaborate nn_heap's constant function, and is very slow on the prefix adders.
design=(-DNN_FAST_SIM); config=config.json
[ "$test" != gates ] && [ -f "$src/$test.S" -o -f "$src/$test.c" ] || { design+=(-DWITH_ACCEL); config=config_accel.json; }
case "$test" in vww|bringup|gates) design+=(-DDATA_64K);; esac
files=$(cd "$repo" && python3 -c "
import json; c=json.load(open('asic/caravel_wrapper/$config'))
fs=[v.replace('dir::../../','') for v in c['VERILOG_FILES'] if 'blackbox' not in v]
print(' '.join(fs))")
with() { if [ -n "${SV2V:-}" ]; then bash -c "$1"; else nix-shell -p haskellPackages.sv2v --run "$1"; fi; }
(cd "$repo" && with "${SV2V:-sv2v} -DSYNTHESIS -DSIM_CLKGATE -DUSE_POWER_PINS ${design[*]} --top=user_project_wrapper $files -w $proj/verilog/rtl/riscv_soc_sv2v.v")

if [ -n "${FAULT:-}" ]; then   # bringup: a stuck address bit, which the program has to find
grep -c "wbs_dat_i, wbs_adr_i\[16:0\]" "$proj/verilog/rtl/riscv_soc_sv2v.v"
sed -i "s/wbs_dat_i, wbs_adr_i\[16:0\]/wbs_dat_i, wbs_adr_i[16:14], 1'b0, wbs_adr_i[12:0]/" "$proj/verilog/rtl/riscv_soc_sv2v.v"
fi
cp "$repo/sim/models/CF_SRAM_1024x32.v" "$proj/verilog/rtl/"
fi

# 2. The test: its cocotb script, its program (built into the firmware's image).
t="$proj/verilog/dv/cocotb/$test"
mkdir -p "$t"
cp "$src/$test.py" "$src/$test.yaml" "$repo/sw/caravel_fw/fast_flash.h" "$t/"
if [ "$test" = bringup ]; then
case "${PART:-}" in vww) set -- "#define SIM_VWW";; speed) set -- "#define SIM_SPEED" "#define NO_VWW";; power) set -- "#define SIM_POWER" "#define NO_VWW";; *) set -- "#define NO_VWW";; esac
VWW="$([ "${PART:-}" != vww ] || echo "${VWW:?the visual wake words .tflite file}")" IMAGES="${IMAGES:-1}" "$repo/sw/bringup/images.sh" "$t"
{ echo "#define SIM"; printf '%s\n' "$@"; cat "$repo/sw/bringup/bringup.c"; } > "$t/$test.c"
elif [ "$test" = gates ]; then
tmp=$(mktemp -d); cp "$src/gates.c" "$t/"
BUILD=1 OUT="$tmp" CDEFS="-DTESTS=1" bash "$repo/bench/kws_accel/run.sh" soc > "$tmp/log"
cp "$tmp/imem.hex" "$tmp/dmem.hex" "$t/"
~/tools/riscv32-gcc/bin/riscv32-unknown-elf-gcc -march=rv32im -mabi=ilp32 -nostdlib -nostartfiles \
    -T "$repo/bench/random/link.ld" -o "$tmp/prog.elf" "$repo/bench/caravel/soc_smoke/soc_smoke.S"
python3 "$repo/riscv-arch-test-config/elf_to_hex.py" "$tmp/prog.elf" "$tmp/p.imem.hex" "$tmp/p.dmem.hex" .text .data > /dev/null
python3 "$repo/sw/caravel_fw/gen_image.py" "$tmp/p.imem.hex" "$tmp/p.dmem.hex" "$t/prog_image.h"; rm -rf "$tmp"
elif [ -f "$src/$test.c" ]; then cp "$src/$test.c" "$t/"   # its own firmware
elif [ "$test" = vww ]; then
tmp=$(mktemp -d)
BUILD=1 OUT="$tmp" bash "$repo/bench/vww/run.sh" "${VWW:?the visual wake words .tflite file}" "${IMAGES:-2}"
python3 "$src/image.py" "$tmp" "$t/vww_image.h"
cp "$repo/sw/caravel_fw/run_vww.c" "$t/vww.c"; rm -rf "$tmp"
else
cp "$repo/sw/caravel_fw/run_program.c" "$t/$test.c"
tmp=$(mktemp -d)
if [ -f "$src/$test.S" ]; then
~/tools/riscv32-gcc/bin/riscv32-unknown-elf-gcc -march=rv32im -mabi=ilp32 -nostdlib -nostartfiles \
    -T "$repo/bench/random/link.ld" -o "$tmp/prog.elf" "$src/$test.S"
python3 "$repo/riscv-arch-test-config/elf_to_hex.py" "$tmp/prog.elf" "$tmp/p.imem.hex" "$tmp/p.dmem.hex" .text .data > /dev/null
else   # also runs it on riscv_soc alone first
OUT="$tmp" CDEFS="-DTESTS=${INPUTS:-4}" bash "$repo/bench/kws_accel/run.sh" soc > "$tmp/log" 2>&1 || true
mv "$tmp/imem.hex" "$tmp/p.imem.hex"; mv "$tmp/dmem.hex" "$tmp/p.dmem.hex"
fi
python3 "$repo/sw/caravel_fw/gen_image.py" "$tmp/p.imem.hex" "$tmp/p.dmem.hex" "$t/prog_image.h"
rm -rf "$tmp"
fi
grep -q "from $test.$test import $test" "$proj/verilog/dv/cocotb/cocotb_tests.py" || \
  echo "from $test.$test import $test" >> "$proj/verilog/dv/cocotb/cocotb_tests.py"

# Short texts go to .srodata, which their linker files leave out: the initial data after it then starts at an odd address
# and the management core traps forever.
sed -i 's/\*(\.rodata \.rodata\.\* \.gnu/*(.srodata .srodata.* .rodata .rodata.* .gnu/' "$env_dir"/caravel_mgmt_soc_litex/verilog/dv/firmware/*.l*d*
# 3. Run (the flow uses `docker run -it`, so give it a pseudo-terminal).
cd "$proj/verilog/dv/cocotb"
rm -rf "sim/$tag"
(until grep -qs "start powering up" "sim/$tag/$sim-$test/test.log" || ! kill -0 $$ 2>/dev/null; do sleep 2; done; flock -u 9) > /dev/null 2>&1 &
export PYTHONUNBUFFERED=1              # the log as it happens
if [ -n "${NATIVE:-}" ]; then
PATH="$env_dir/native:$env_dir/venv-cocotb/bin:$PATH" USER="$(id -un)" script -qec \
  "caravel_cocotb -t $test -tag $tag -sim $sim -no_wave" "$env_dir/$tag.log" > /dev/null 2>&1 || true
else
sg docker -c "script -qec '$env_dir/venv-cocotb/bin/caravel_cocotb -t $test -tag $tag -sim $sim -no_wave' /dev/null" > /dev/null 2>&1 || true
fi
log="sim/$tag/$sim-$test/test.log"
grep -E "\[TEST\]|TESTS=" "$log" | cut -c1-200
grep -q "FAIL=0" "$log"
