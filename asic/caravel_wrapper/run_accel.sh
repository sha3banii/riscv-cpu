#!/usr/bin/env bash
# Layout of the whole user area with the accelerator (config_accel.json) in
# OpenLane 2's container:   PDK_ROOT=<dir with sky130A> run_accel.sh [openlane arguments]
# Two passes. The last setup repair copies cells after the electrical repair, and
# a few then miss the library's slew limit. The second pass repairs only those
# (real limits; with the default fanout of 10 it adds 1,500 buffers) and hold:
#   run_accel.sh --run-tag x --to RiscvCpu.TimingPostGRT
#   HOLD_ONLY=1 run_accel.sh --run-tag y --from RiscvCpu.AllCornerRepairDesignPostGRT \
#       --with-initial-state /work/asic/caravel_wrapper/runs/x/<n>-riscvcpu-timingpostgrt/state_out.json \
#       --skip OpenROAD.RepairAntennas -c MAX_FANOUT_CONSTRAINT=1000 -c MAX_TRANSITION_CONSTRAINT=1.2 \
#       -c MAX_CAPACITANCE_CONSTRAINT=1.0 -c GRT_DESIGN_REPAIR_MAX_SLEW_PCT=0 -c GRT_DESIGN_REPAIR_MAX_CAP_PCT=0 \
#       -c GRT_RESIZER_HOLD_SLACK_MARGIN=0.2 --to RiscvCpu.TimingPostGRT
#   run_accel.sh --run-tag z --from OpenROAD.STAMidPNR-3 --with-initial-state <y's timingpostgrt> -c MAX_...=(as above)
# As for the final layout (m9), continue from y's timingpostgrt instead of z, KEEP_BUFFERS=1, limits as above:
#   --run-tag p --from RiscvCpu.TidyPlacement --skip OpenROAD.RepairAntennas \
#       --skip RiscvCpu.AllCornerRepairDesignPostGRT -c GRT_RESIZER_HOLD_SLACK_MARGIN=0.13 --to RiscvCpu.TimingPostGRT
#   --run-tag z --from OpenROAD.STAMidPNR-3 --with-initial-state <p's timingpostgrt>
# z takes out gates that drive nothing (RemoveUnreadGates), routes (DetailedRouting), puts antenna diodes under the
# finished wires (DiodesUnderWires), and gives what is left to the old loop (DetailedRoutingAntennaRepair).
# x and y start with RiscvCpu.TidyPlacement too; m9 was made without it there: --skip RiscvCpu.TidyPlacement.
# Rounds of edits on a routed layout: ROUTED_EDITS=<file> ... --from RiscvCpu.DetailedRouting (asic/flow/routed_eco.sh).
# The layout before (j3) had two more passes before z: setup and hold with the real limits
# (y's options, without HOLD_ONLY, --from and --to RiscvCpu.TimingPostGRT), then y again.
# CTS_BALANCE=1 evens out the clock levels across the clock gates: 2,300 more
# buffers and 18% more chip energy for nothing (docs/nn_accel.md).
# CLOCK_TREE=user_clock2 builds the clock tree with asic/flow/openlane_plugin_riscv_cpu/clock_tree.py
# instead of TritonCTS; CLOCK_TREE_EXTRA=<file> adds asic/flow/clock_plan.sh's delays.
# OpenLane's own DRC and LVS steps are left out unless FULL_CHECKS=1: run
# asic/flow/check_layout.sh on the result instead (minutes, not three hours).
# Needs asic/cf_sram/fetch.sh first. Wire load: asic/nn_accel/run.sh.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
rc=$(sed -n 's/^rc="\(.*\)"$/\1/p' "$root/asic/nn_accel/run.sh")
skip=(--skip Magic.DRC --skip KLayout.DRC --skip Checker.MagicDRC --skip Checker.KLayoutDRC --skip Netgen.LVS --skip Checker.LVS)
[ "${FULL_CHECKS:-0}" = 1 ] && skip=()
exec docker run --rm -v "$root":/work -v "$PDK_ROOT":/pdk:ro -e LAYERS_RC="${LAYERS_RC-$rc}" -e HOLD_ONLY="${HOLD_ONLY:-0}" -e KEEP_BUFFERS="${KEEP_BUFFERS:-0}" -e ECO_SWAP="${ECO_SWAP:-}" -e LAYOUT_EDITS="${LAYOUT_EDITS:-}" -e ROUTED_EDITS="${ROUTED_EDITS:-}" -e CTS_BALANCE="${CTS_BALANCE:-0}" -e CLOCK_TREE="${CLOCK_TREE-}" -e CLOCK_TREE_EXTRA="${CLOCK_TREE_EXTRA:-}" -e CLOCK_TREE_PARAMS="${CLOCK_TREE_PARAMS:-}" -e PDK_ROOT=/pdk -e PYTHONPATH=/work/asic/flow \
    -w /work/asic/caravel_wrapper "${OPENLANE_IMAGE:-ghcr.io/efabless/openlane2:2.3.10}" \
    openlane --manual-pdk --pdk-root /pdk --pdk sky130A config_accel.json "${skip[@]}" "$@"
