#!/usr/bin/env bash
# ChipFoundry's submission checker (cf-precheck, in their container) on a
# signed-off run. Assembles the project folder a submission needs, then runs
# the given checks (default: all).
#
# Usage: ./run_precheck.sh <run dir> [check ...]     results in <run dir>/precheck/
# Needs: docker pull chipfoundry/mpw_precheck; the golden Caravel in
# $GOLDEN_CARAVEL (default ~/tools/precheck_src/caravel-lite, a clone of
# github.com/chipfoundry/caravel-lite, with gds/user_project_wrapper_empty.gds.gz
# unpacked).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; run="$(cd "$1" && pwd)"; shift
golden="${GOLDEN_CARAVEL:-$HOME/tools/precheck_src/caravel-lite}"
pdk=$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1); pdk_root=$(dirname "$pdk")
top=user_project_wrapper; p="$run/precheck"
mkdir -p "$p"/{gds,lvs/$top,verilog/rtl,verilog/gl,out}
ln -f "$(ls "$run"/*-magic-streamout/$top.gds | tail -1)" "$p/gds/$top.gds"
cp "$here/lvs_config.json" "$p/lvs/$top/"
cp "$here/user_defines.v" "$p/verilog/rtl/"
cp "$(ls "$run"/*-openroad-fillinsertion/$top.pnl.v | tail -1)" "$p/verilog/gl/$top.v"
docker run --rm --memory 11g --network none -u "$(id -u):$(id -g)" -e HOME=/tmp \
  -w "$p/out" -v "$p:$p" -v "$golden:$golden:ro" -v "$pdk_root:$pdk_root:ro" \
  -e PDK_ROOT="$pdk_root" -e PDK=sky130A -e GOLDEN_CARAVEL="$golden" \
  chipfoundry/mpw_precheck:latest \
  cf-precheck -i "$p" -p "$pdk" -c "$golden" -o "$p/out" "$@"
