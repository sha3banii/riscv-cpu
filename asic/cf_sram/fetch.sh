#!/usr/bin/env bash
# Fetch ChipFoundry's SRAM macro (pinned) into ./vendor. Its Verilog carries a
# proprietary notice (use only for ChipFoundry shuttles), so none of its files
# are committed here; a tapeout with it costs a flat fee per project
# (docs/design-notes.md, 2026-12-21).
set -euo pipefail
cd "$(dirname "$0")"
[ -d vendor ] || git clone -q https://github.com/chipfoundry/CF_SRAM_1024x32.git vendor
git -C vendor checkout -q b722e3d
ls vendor/lib | wc -l
python3 make_flow_lef.py
