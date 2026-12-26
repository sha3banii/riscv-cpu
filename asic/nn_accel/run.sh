#!/usr/bin/env bash
# Layout of nn_accel alone with OpenLane 2's official container.
#   PDK_ROOT=<dir with sky130A> run.sh [openlane arguments, e.g. --run-tag x]
set -euo pipefail
# Wire load and resistance per micron (pF, kOhm) for OpenROAD's estimates while
# it places and repairs. Load: total of the extracted wires of three layouts of
# this block (slowest-wire corner) over their length. Without this OpenROAD
# takes the PDK's tech LEF, half as much, and leaves slow paths unrepaired.
# OpenLane 2.3 reads it from the environment only; it has no such setting.
rc="met1 1.84e-4 8.93e-4,met2 1.84e-4 8.93e-4,met3 1.84e-4 1.57e-4,met4 1.84e-4 1.57e-4,met5 1.84e-4 1.78e-5"
root="$(cd "$(dirname "$0")/../.." && pwd)"
exec docker run --rm -v "$root":/work -v "$PDK_ROOT":/pdk:ro -e LAYERS_RC="${LAYERS_RC-$rc}" -e PDK_ROOT=/pdk -e PYTHONPATH=/work/asic/flow \
    -w /work/asic/nn_accel "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" \
    openlane --manual-pdk --pdk-root /pdk --pdk sky130A config.json "$@"
