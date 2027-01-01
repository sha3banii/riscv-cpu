#!/usr/bin/env bash
# ChipFoundry's submission checker (cf-precheck, in their container) on a
# signed-off run. Assembles the project folder a submission needs, then runs
# the given checks (default: all).
#
# Usage: ./run_precheck.sh <run dir> [check ...]     results in <run dir>/precheck/
#        ./run_precheck.sh <make_submission.sh's folder> [check ...]    results in <folder>.precheck/
# Needs: docker pull chipfoundry/mpw_precheck; the golden Caravel in
# $GOLDEN_CARAVEL (default ~/tools/precheck_src/caravel-lite, a clone of
# github.com/chipfoundry/caravel-lite, with gds/user_project_wrapper_empty.gds.gz
# unpacked).
# $PDK_ROOT must be the sky130 version ChipFoundry pins (open_pdks 3e0e31d, from
# github.com/chipfoundry/ciel-releases). With 1.0.471, LVS fails on a good layout:
# its antenna diode has other parameter names. Default: volare's first sky130A.
# OUT: result folder, to run groups of checks at the same time (start them some
# seconds apart). CHECKER: a clone of github.com/chipfoundry/cf-precheck to use
# instead of the container's own version (1.3.8 against 1.4.0 on 2026-12-27, with
# fewer sky130 rules).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; run="$(cd "$1" && pwd)"; shift
golden="${GOLDEN_CARAVEL:-$HOME/tools/precheck_src/caravel-lite}"
pdk="${PDK_ROOT:+$PDK_ROOT/sky130A}"; pdk="${pdk:-$(ls -d ~/.volare/volare/sky130/versions/*/sky130A | head -1)}"
pdk_root=$(dirname "$pdk"); out="${OUT:-out}"
top=user_project_wrapper; p="$run/precheck"
if [ -d "$run/gds" ]; then    # make_submission.sh's folder: on a copy, as the checker unpacks the layout in place
  p="$run.precheck"; [ -d "$p" ] || cp -r "$run" "$p"; mkdir -p "$p/$out"
else
mkdir -p "$p"/{gds,lvs/$top,verilog/rtl,verilog/gl}; mkdir -p "$p/$out"
ln -f "$(ls "$run"/*-magic-streamout/$top.gds | tail -1)" "$p/gds/$top.gds"
cp "$here/lvs_config.json" "$p/lvs/$top/"
cp "$here/user_defines.v" "$p/verilog/rtl/"
cp "$(ls "$run"/*-openroad-fillinsertion/$top.pnl.v | tail -1)" "$p/verilog/gl/$top.v"
fi
docker run --rm --memory 11g --network none -u "$(id -u):$(id -g)" -e HOME=/tmp \
  -w "$p/$out" -v "$p:$p" -v "$golden:$golden:ro" -v "$pdk_root:$pdk_root:ro" \
  ${CHECKER:+-v "$CHECKER/src/cf_precheck:/usr/local/lib/python3.9/site-packages/cf_precheck:ro"} \
  -e PDK_ROOT="$pdk_root" -e PDK=sky130A -e GOLDEN_CARAVEL="$golden" \
  chipfoundry/mpw_precheck:latest \
  cf-precheck -i "$p" -p "$pdk" -c "$golden" -o "$p/$out" "$@"
