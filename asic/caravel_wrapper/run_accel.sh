#!/usr/bin/env bash
# Layout of the whole user area with the accelerator (config_accel.json) in
# OpenLane 2's container:   PDK_ROOT=<dir with sky130A> run_accel.sh [openlane arguments]
# Needs asic/cf_sram/fetch.sh first. Wire load: asic/nn_accel/run.sh.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
rc=$(sed -n 's/^rc="\(.*\)"$/\1/p' "$root/asic/nn_accel/run.sh")
exec docker run --rm -v "$root":/work -v "$PDK_ROOT":/pdk:ro -e LAYERS_RC="${LAYERS_RC-$rc}" -e PDK_ROOT=/pdk -e PYTHONPATH=/work/asic/flow \
    -w /work/asic/caravel_wrapper "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" \
    openlane --manual-pdk --pdk-root /pdk --pdk sky130A config_accel.json "$@"
