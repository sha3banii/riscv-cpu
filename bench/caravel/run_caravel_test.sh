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
# Needs Docker access (the user in the docker group; `sg docker` covers a
# shell started before that).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
env_dir="${CARAVEL_ENV:-$HOME/tools/caravel_env}"
proj="$env_dir/proj"
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh

if [ "${1:-}" = setup ]; then
  mkdir -p "$env_dir"; cd "$env_dir"
  for r in caravel caravel_mgmt_soc_litex caravel_user_project; do
    [ -d "$r" ] || [ "$r" = caravel_user_project -a -d proj ] || git clone -q --depth 1 "https://github.com/efabless/$r.git" "$r"
  done
  [ -d proj ] || { mv caravel_user_project proj; rm -rf proj/.git; }
  rm -f proj/verilog/rtl/user_project_wrapper.v proj/verilog/rtl/user_proj_example.v
  cat > proj/verilog/includes/includes.rtl.caravel_user_project <<'EOF'
# riscv-cpu user design: sv2v-converted RTL (rtl/*.sv -> riscv_soc_sv2v.v).
# The SRAM macro's model comes from the management core: it uses the same macro.
-v $(USER_PROJECT_VERILOG)/rtl/riscv_soc_sv2v.v
EOF
  pdk_root=$(dirname "$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)")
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
  [ -d venv-cocotb ] || { nix-shell -p python312 --run "python3 -m venv venv-cocotb"; \
    ./venv-cocotb/bin/python3 -m pip install -q --upgrade pip caravel-cocotb; }
  sg docker -c "docker pull efabless/dv:cocotb"
  echo "setup done in $env_dir"
  exit 0
fi

test="${1:?usage: run_caravel_test.sh setup | <test> [tag]}"
tag="${2:-$test}"
src="$here/$test"

# 1. Our design as one plain-Verilog file (the ASIC flow's file list).
files=$(cd "$repo" && python3 -c "
import json; c=json.load(open('asic/core_sram/config.json'))
fs=[v.replace('dir::../../','') for v in c['VERILOG_FILES'] if 'asic_core_sram_top' not in v and 'blackbox' not in v]
print(' '.join(fs+['rtl/riscv_soc.sv','rtl/user_project_wrapper.sv']))")
(cd "$repo" && nix-shell -p haskellPackages.sv2v --run \
  "sv2v -DSYNTHESIS -DUSE_POWER_PINS --top=user_project_wrapper $files -w $proj/verilog/rtl/riscv_soc_sv2v.v")

# 2. The test: its cocotb script, its program (built into the firmware's image).
t="$proj/verilog/dv/cocotb/$test"
mkdir -p "$t"
cp "$src/$test.py" "$src/$test.yaml" "$t/"
cp "$repo/sw/caravel_fw/run_program.c" "$t/$test.c"
tmp=$(mktemp -d)
~/tools/riscv32-gcc/bin/riscv32-unknown-elf-gcc -march=rv32im -mabi=ilp32 -nostdlib -nostartfiles \
    -T "$repo/bench/random/link.ld" -o "$tmp/prog.elf" "$src/$test.S"
python3 "$repo/riscv-arch-test-config/elf_to_hex.py" "$tmp/prog.elf" "$tmp/p.imem.hex" "$tmp/p.dmem.hex" .text .data > /dev/null
python3 "$repo/sw/caravel_fw/gen_image.py" "$tmp/p.imem.hex" "$tmp/p.dmem.hex" "$t/prog_image.h"
rm -rf "$tmp"
grep -q "from $test.$test import $test" "$proj/verilog/dv/cocotb/cocotb_tests.py" || \
  echo "from $test.$test import $test" >> "$proj/verilog/dv/cocotb/cocotb_tests.py"

# 3. Run (the flow uses `docker run -it`, so give it a pseudo-terminal).
cd "$proj/verilog/dv/cocotb"
rm -rf "sim/$tag"
sg docker -c "script -qec '$env_dir/venv-cocotb/bin/caravel_cocotb -t $test -tag $tag -no_wave' /dev/null" > /dev/null 2>&1 || true
log="sim/$tag/RTL-$test/test.log"
grep -E "\[TEST\]|TESTS=" "$log" | cut -c1-200
grep -q "FAIL=0" "$log"
