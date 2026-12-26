#!/usr/bin/env bash
# Layout of nn_accel alone with OpenLane 2's official container.
#   PDK_ROOT=<dir with sky130A> run.sh [openlane arguments, e.g. --run-tag x]
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
exec docker run --rm -v "$root":/work -v "$PDK_ROOT":/pdk:ro -e PDK_ROOT=/pdk -e PYTHONPATH=/work/asic/flow \
    -w /work/asic/nn_accel "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" \
    openlane --manual-pdk --pdk-root /pdk --pdk sky130A config.json "$@"
