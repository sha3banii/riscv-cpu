# Handoff: layout flow findings for the full chip (2026-12-26)

From the cloud session that built the accelerator, for whoever runs the next
full-chip layout. Everything is on branch `claude/hopeful-brahmagupta-cfgzom`.
Nothing here needs a merge; to read or take single files:

    git fetch origin claude/hopeful-brahmagupta-cfgzom
    git show FETCH_HEAD:docs/handoff_layout_flow.md
    git checkout FETCH_HEAD -- asic/flow/early_sta.sh asic/flow/early_sta.tcl asic/flow/fast_lvs.py asic/flow/fast_lvs_test.py

## 1. OpenROAD assumes half the real wire load

While it places, buffers and repairs, OpenROAD estimates wires with the
capacitance in the PDK's tech LEF: about 0.085fF/um on met1. The extracted wires of
three finished layouts of the accelerator have 0.18fF/um. On long nets the load
was 1.6 to 1.9 times the estimate, so repair stopped too early.

OpenLane 2.3's scripts (`common/set_rc.tcl`) read `LAYERS_RC`, but OpenLane has no
such config variable and does not warn. It has to be in the environment:

    export LAYERS_RC="met1 1.84e-4 8.93e-4,met2 1.84e-4 8.93e-4,met3 1.84e-4 1.57e-4,met4 1.84e-4 1.57e-4,met5 1.84e-4 1.78e-5"

(layer, pF/um, kOhm/um; load from the `max` corner), before `nix-shell --run
"openlane ..."`. In a container: `docker run -e LAYERS_RC=...`
(`asic/nn_accel/run.sh`). `nix-shell --pure` would drop it.

Same accelerator RTL, same 10.5ns target, accelerator alone, both layouts
clean in DRC (Magic, KLayout), antennas and LVS (netgen):

| | Default | With `LAYERS_RC` |
|---|---|---|
| Slow corner | 11.26ns, 88.8MHz | 10.12ns, 98.8MHz |
| Pins over the slew limit, slow corner | 291 | 0 |
| Cell area | 0.426mm2 | 0.449mm2 |
| Power running keyword spotting, typical, 100MHz | 33.7mW | 35.7mW |

**Not tried on the full chip.** No setting for it was found in this repository's
scripts at `7ad5432`; the unpushed commits were not visible here. The gain may
differ: `asic/caravel_wrapper` repairs setup only at the typical and fast corners
(`RSZ_CORNERS`), and the SRAMs cap the typical clock at 125MHz.

**Check it first on a finished chip run** (a minute, no layout): sum the wire
load and divide by the length, then compare with 1.84e-4.

    awk '/^\*D_NET/{s+=$3} END{print s, "pF"}' <run>/final/spef/max/*.spef
    grep '"route__wirelength"' <run>/final/metrics.json      # um

## 2. Slow-corner timing before routing: `asic/flow/early_sta.sh`

OpenLane reports only the typical corner before routing. This times the slow corner
from the placed or globally routed design in about 10 seconds. With the load above
it was between 4% fast and 6% slow (placed), or 6 to 7% slow (routed), against
three finished accelerator layouts. The script uses Docker; with Nix, run the Tcl:

    STEP=<run>/<n>-openroad-resizertimingpostgrt MODE=routed RC="$LAYERS_RC" \
      PDK_LIB="<sky130_fd_sc_hd ss lib> <CF_SRAM ss lib>" \
      openroad -exit asic/flow/early_sta.tcl

Use `...postcts` with `MODE=placed`. A second library (macros) is supported but
not tested.

## 3. LVS in seconds: `asic/flow/fast_lvs.py`

    python3 asic/flow/fast_lvs.py <run>/final/spice/<top>.spice <run>/final/pnl/<top>.pnl.v <top>

Magic keeps the cell names, so the match only has to be checked, not searched for:
3 seconds against netgen's 41 minutes, same verdict on three layouts, and 120 of 120
planted errors found. Not tried with SRAM macros. Constants, buses on pins or
`assign` in the netlist make it stop with a message. Keep netgen for the final
signoff.

## 4. Smaller things

- `RUN_HEURISTIC_DIODE_INSERTION: false`: 24,200 antenna diodes became 2,400, and
  the cell area fell by 0.05mm2 (with other changes). Routing repair fixed the
  antennas in two of three runs; the third had one pin 2% over, fixed
  by continuing as below.
- To continue antenna repair without routing again:
  `openlane --run-tag new --with-initial-state <run>/<n>-riscvcpu-detailedroutingantennarepair/state_out.json --from RiscvCpu.DetailedRoutingAntennaRepair config.json`
- `KLAYOUT_DRC_THREADS` is unset by default.

## 5. The accelerator

`docs/nn_accel.md`. New files `rtl/nn_accel.sv` and `rtl/nn_accel_port.sv`; the changes
to `core_pipelined.sv` and `riscv_soc.sv` are behind `ACCEL`, default 0. For the ASIC
define `NN_CLKGATE`. It is based on `7ad5432`; moving it onto the newest core waits
for that core to be pushed, and a full-chip layout for the owner's go-ahead.
