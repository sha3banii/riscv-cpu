#!/usr/bin/env bash
# Our SRAM model against ChipFoundry's (asic/cf_sram/fetch.sh gets it), ~5s.
set -euo pipefail
cd "$(dirname "$0")"; o=$(mktemp -d); trap 'rm -rf "$o"' EXIT
. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
nix-shell -p iverilog --run "iverilog -g2012 -gspecify -o $o/t tb_sram_vs_vendor.sv models/CF_SRAM_1024x32.v ../asic/cf_sram/vendor/hdl/beh_models/CF_SRAM_1024x32.tt_180V_25C.v && vvp $o/t" | tee "$o/log" | tail -12
grep -q ': 0 differences' "$o/log"
