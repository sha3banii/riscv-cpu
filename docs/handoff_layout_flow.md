# Handoff: layout flow findings for the full chip (2026-12-26)

From the cloud session that built the accelerator, for whoever runs the next
full-chip layout. On `master` since 2026-12-28, with everything it describes.
Unpushed work elsewhere (`c13`) is to be rebased onto `master`.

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

**On the full chip** (core `c9` plus the accelerator, `asic/caravel_wrapper/run_accel.sh`)
the slow corner went from `c9`'s 71.5MHz to **87.7MHz**, hold met in all corners.
That is this setting together with section 5's recipe; the parts were not
measured one by one. No setting for it was found in this repository's scripts at
`7ad5432`; the unpushed commits were not visible here.

With the right load, OpenLane's usual repair margins overcorrect: use 15%, not
30 to 45% (`*_DESIGN_REPAIR_MAX_SLEW_PCT`, `*_MAX_CAP_PCT`).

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

Use `...postcts` with `MODE=placed`. On the full chip, with the SRAM library, it
said 82.6MHz (routed) where the layout gave 86.4, and 84.6 where it gave 87.7. Its
hold figure was 0.07 to 0.09ns too optimistic in the fast corner: leave at least
0.12ns.

## 3. LVS in seconds: `asic/flow/fast_lvs.py`

    python3 asic/flow/fast_lvs.py <run>/final/spice/<top>.spice <run>/final/pnl/<top>.pnl.v <top>

Magic keeps the cell names, so the match only has to be checked, not searched for:
3 seconds against netgen's 41 minutes, same verdict on three layouts, and 120 of 120
planted errors found. The full chip with its 20 SRAMs (812,957 cells, 79,533 nets) takes 23
seconds; netgen took 90 to 95 minutes; same verdict on two layouts; 33 of 33 planted errors
found. Keep netgen for the final signoff.

## 4. Smaller things

- `RUN_HEURISTIC_DIODE_INSERTION: false`: 24,200 antenna diodes became 2,400, and
  the cell area fell by 0.05mm2 (with other changes). Routing repair fixed the
  antennas in two of three runs; the third had one pin 2% over, fixed
  by continuing as below.
- To continue antenna repair without routing again:
  `openlane --run-tag new --with-initial-state <run>/<n>-riscvcpu-detailedroutingantennarepair/state_out.json --from RiscvCpu.DetailedRoutingAntennaRepair config.json`
- `KLAYOUT_DRC_THREADS` is unset by default.

## 5. Recipe for the full chip

What the chip layout needed beyond section 1 (`run_accel.sh`, `config_accel.json`):

1. **Setup repair at the slow corner after global routing**, own step
   `RiscvCpu.TimingPostGRT`. It copies cells after the electrical repair, so a few
   pins then miss the slew limit.
2. **A second, small repair pass** with the real limits (slew 1.2ns, capacitance
   1.0pF, fanout 1000, margins 0) and hold only (`HOLD_ONLY=1`, margin 0.2ns). With
   the default fanout limit of 10 this pass added 1,500 buffers and lost speed.
3. **More hold uncertainty at the SRAMs** (0.30ns, `make_pnr_sdc.sh`).
4. **One or two hold misses left after routing:** `ECO_SWAP="cell=master ..."`
   swaps cells on the routed design and reroutes only their nets, about 10 minutes
   instead of an hour.

**The second chip layout** (new core, 89.8MHz, `config_accel.json` as committed) needed more:

5. **Repeat the repair after the hold pass:** setup and hold with the real limits, then
   one more electrical and hold-only pass. Slow-corner estimate 88.5, 89.8, 91.1MHz.
6. **Synthesis for area** (`SYNTH_STRATEGY` AREA 0), and a 10.4ns target.
7. **Look at which net misses slew.** The last 23 pins were one clock net: a `clkbuf_8`
   with 18 sinks, two of them SRAMs. A `clkbuf_16` fixed it.
8. **Don't share registers between the core and a block with a different clock arrival:**
   the hold delay cells for the block land in the core's path. Separate copies cost little.
9. **Only the routed figure counts.** Estimate against routed: 84.4 to 87.0, 86.8 to 83.1,
   91.0 to 89.8MHz.

10. **Don't use `and2_0` for `ECO_SWAP`.** Next to a decap filler it broke a poly-contact
    spacing rule (`npc.2`, 0.16um where 0.27um is needed), which only KLayout's rules showed, over
    an hour later. A slower buffer (`clkbuf_1`, `buf_6`) fixed the hold paths instead. Rerun
    KLayout after any swap.

11. **Run ChipFoundry's precheck with their sky130 version** (open_pdks `3e0e31d`, from
    `github.com/chipfoundry/ciel-releases`, as `PDK_ROOT` for `run_precheck.sh`). With
    our 1.0.471 its LVS fails on a good layout, because of the antenna diode's
    parameter names. LVS takes about 1.5 hours, the rest under half an hour in three
    parallel groups (`OUT`). Use the newest checker (`CHECKER`).

12. **Sign off at -40C as well as 100C.** At 1.60V the cold slow corner is the slower one:
    `j3` closes at 89.8MHz at 100C and 74.7MHz at -40C, with one hold miss there. `c9` and
    `c13` were judged at 100C only. `config_accel.json` now has both corners, and repair
    and clock tree use the cold one.

13. **5% on-chip variation is now in our timing** (`TIME_DERATING_CONSTRAINT`,
    `user_project_wrapper.sdc`). `j3` was signed off without it. With it, `j3`'s routed figures go
    from 11.07 to 11.90ns at 100C and from 13.39 to 14.40ns at -40C. Compare only figures
    that both have it.

14. **Checks take minutes while iterating.** 79% of a pass on `j3` was checking, not routing (first
    route 35 minutes, 8%). `run_accel.sh` leaves OpenLane's DRC and LVS out unless `FULL_CHECKS=1`;
    `asic/flow/check_layout.sh <run>` does LVS in under a minute and KLayout's device-layer
    rules in 7. Magic's DRC and KLayout's metal rules (about 10GB, run it alone) are options
    of it. Final signoff still runs everything.

15. **Our own clock tree** (`CLOCK_TREE=user_clock2`, `asic/flow/openlane_plugin_riscv_cpu/clock_tree.py`).
    With 320 clock gates, TritonCTS built 10 to 14 levels and the clock reached the registers
    over a spread of 5ns. The replacement copies each clock gate next to the registers it feeds and
    makes those copies the last level of one shallow tree, then resizes its drivers until the
    branches arrive together. `clock_plan.sh` then finds which registers need their clock a
    little later, and the tree is built again with that (`CLOCK_TREE_EXTRA`). Same netlist,
    placement and repair, before routing, with item 13's 5%:

    | | TritonCTS | Our tree and plan |
    |---|---|---|
    | Shortest cycle, 1.60V, -40C | 16.85ns | **13.32ns** |
    | Shortest cycle, 1.60V, 100C | 14.47ns | **11.75ns** |
    | Hold buffers | 4,059 | **1,223** |
    | Cell area | 3.207mm2 | **3.144mm2** |
    | Clock power, typical, 80MHz, default activity | 21.2mW | **18.4mW** |

    Hold is met before routing at the four corners checked, by 0.05ns or more after the uncertainty.
    A second round of planning gave nothing more (13.40ns). The delays belong to one placement:
    after a new placement, plan again. The final layout of the 64-multiplier chip uses it (item 21).

    The table's netlist had the fault of item 16 (a few gates of the bank decoder). The corrected one, newly
    placed, is slower: 14.83ns with the tree, 14.13 with the plan, 13.86 after a second setup
    repair (which needs hold repair again: -0.19ns in the fast corner). The core's fetch path to the
    program SRAMs sets it; placements differ by up to 1ns there. Function: all 15,125
    clock pins keep their gate and enable, and `run_accel_gls.sh` passes on the netlist with the tree.

16. **Simulate the netlist right after synthesis** (`NETLIST=... bench/gls/run_accel_gls.sh`, about
    8 minutes). OpenLane's Yosys 0.46 reads `~W'(x)` of a constant as `W'(x)`, without a warning (0.72 is right).
    `sram_banks.sv` decoded its banks that way: with 16 SRAMs it only renumbered them, with 12 the
    first 16KB of data memory had none, which no RTL simulation or timing check shows. Write
    `W'(~x)`. If `c13` or later code has that pattern (`grep "~[A-Za-z0-9_]*'(" rtl/*.sv`), check it.

17. **Compare global routing's wire length with the placement's** ("Total wirelength" in the
    globalrouting log, `route__wirelength__estimated`). With the SRAM rows where `j3` had them the
    64-multiplier accelerator didn't fit between them, a third of the logic went above the upper row, and
    routing took 47% more wire than the placement: 14.1ns before routing became 18.5ns after it, and repair
    couldn't win it back. `gen_placement.py accel` (upper row 360um higher, all program SRAMs at the
    bottom) and 60% density instead of 40%: 9.0 to 7.6m of wire, 14.2ns after repair, with 54 pins
    over 1.5ns slew left (the last ones went with item 21). `clock_plan.sh` now plans on the global route too.
    The next design put a tenth of its logic above the upper row again (9.6m of wire, and the router stuck on
    removing overflow) although there was room beside the middle: `FP_OBSTRUCTIONS` now keeps that area free of cells.
    That left 2.6m more than the placement needs: some 850 wires of the outer SRAM row through the 45um gaps of the inner one, and
    2mm detours, clock nets among them (the SRAMs' clock arrived 1.6ns before the registers'). `accel` therefore has
    no outer row now: two rows, and four SRAMs at the ends of the middle.

18. **Bound the antenna repair before routing.** 25 iterations at a 50% margin inserted 26,000 diodes,
    then hung rerouting a few nets. 4 at 10% (`config_accel.json`) insert 8,200 and leave 13 pins or fewer to the
    repair after routing.

19. **Time routed layouts with `asic/flow/signoff_sta.sh`, not OpenLane's `STAPostPNR`.** The OpenSTA 2.6
    in OpenLane 2.3.10 can't match extracted names of cells below a kept hierarchy (`g_buf\[5\].u_mq/_71_`).
    It prints "net ... not found" into `sta.log`, thousands of times, and times those nets with their wire
    missing or incomplete. 3.2 matches all of them. The errors go both ways: a first routing
    of the 64-multiplier chip showed 5 hold misses that aren't there (-0.023 against +0.074ns), and
    `j3` is 11.32ns at 100C, not 11.07 (its rules: no variation allowance; hold still passes in its
    three corners, by 0.08ns). With the 5% allowance `j3` misses hold in three of four corners, by 0.97ns
    at -40C. **Check `c9`, `c13` and later layouts:** `grep -c "net .* not found" <run>/*stapostpnr*/*/sta.log`.
    The script takes half a minute and fails if a name isn't matched.

20. **Last nanosecond: small edits, then route again (35 minutes).** `LAYOUT_EDITS=<file>`
    (`layout_edits.tcl`): move a register's clock pin up its own branch, a buffer after an overloaded output,
    another gate size. Registers that start the longest paths often have spare time before them.

    Superseded by item 21 where a routed layout exists: every new global route moves all wires, and two
    of these rounds from nearly the same netlist were estimated 1.2ns apart (13.83 and 15.03ns).

21. **Repair the routed layout itself, and route only what changed** (`asic/flow/routed_eco.sh`, then
    `ROUTED_EDITS=<file> run_accel.sh --from RiscvCpu.DetailedRouting`; the usage is in the
    script). On the extracted wires it exchanges cells on the slow paths in place, in the cold slow and the
    fast corner at once: delay cells that hold repair left on slow paths (1.5ns each), sizes that fit
    the free sites, delays in the clock tree. New buffers, split nets and clock taps are given by hand. 10 minutes of
    search and 15 of routing per round, and what isn't touched stays:

    | -40C, 1.60V, 5% allowance | Nets routed again | Shortest cycle | Slew and load misses |
    |---|---|---|---|
    | Routed as usual | all | 14.37ns | 45 |
    | Round 1, 119 edits | 278 | 14.07ns | 6 |
    | Round 2, 58 edits | 130 | 14.09ns | 0 |
    | Round 3, 17 edits | 50 | **13.95ns** | 0 |

    - It never uses the cells in the PDK's `drc_exclude.cells` (`and2_0`, `or2_0`, `buf_16`, `mux4_4`, ...).
      Round 1 did not know the list; round 2 replaced them. `ECO_SWAP` and `LAYOUT_EDITS` don't check it.
    - OpenROAD's `repair_antennas` drops route guides of edited nets, and the router then stops with
      `DRT-0218`. `drt_antenna.tcl` puts them back.

22. **Check the neighbours right after routing** (`asic/flow/check_neighbours.py <def> <cell LEF>`, 2 seconds). A tie
    cell (`conb_1`) against the left edge of an `and3_1`, and a few other pairs, break the poly-contact rule `npc.2`;
    neither placer nor router knows, and KLayout says so only after export. The list
    (`npc_neighbours.txt`) is computed from the cells. On our layouts it found what KLayout found: 2 and 0.
    `flip <cell>` in the edits file fixes one. This is also what item 10 was about.

23. **Check the power grid with real supply points.** OpenLane's IR drop report assumes the supply comes in all
    over the top metal and showed 0.06%. With four points on the edge ring and twice the measured power it is
    28mV on each rail (3.2% together).

24. **Move whole clock gates, not only registers** (`MOVEPASS=1 routed_eco.sh`). With most registers behind clock gates, the
    slow paths often start or end in one group. The search tries every register clock, and every gate with its registers, one
    buffer further up. It also reads all slow paths of the report now (300), and never lets a swap push an edge over the slew limit.

    | Final layout, 5% allowance | -40C, 1.60V | Hold, fast corner | Slew and load misses |
    |---|---|---|---|
    | Routed as usual | 14.81ns | +0.047ns | 387 / 37 |
    | Round 1, 105 edits | 13.97ns | +0.047ns | 36 / 0 |
    | Round 2, 65 edits | 13.84ns | +0.034ns | 9 / 0 |
    | Rounds 3 and 4, 25 edits | 13.89ns | +0.023ns | 4 / 0 |
    | Straightened wires (item 25), two cells moved onto their sites | **13.89ns** | **+0.024ns** | **0 / 0** |

    More repair between global and detailed routing did not help: five variants were estimated at 15.1 to 20.6ns.

25. **Straighten detoured wires** (`asic/flow/straighten.sh`). A new buffer inherits the route guides of the whole net it splits: one
    needed 150um and got 2.7mm. Global routing makes detours too. 373 nets of the layout were at least 250um and 1.6 times longer
    than needed. The script plans short ways for them as `guide` lines, for the same edits file.
    - **Plan with the wires that are there.** The first version counted route guides and a hopeful number of tracks. It put more wire
      than fits in 255 places, and routing stalled at 430 violations after four hours. With the real wires, and no place filled over 80%,
      168 nets went from 213 to 97mm (planned) and routing took 25 minutes.
    - It cleared the last slow edges. Clock speed and energy did not change.
26. **When routing stalls, stop it.** Rounds that remove nothing took 35 minutes each. Antenna repair now ends after two rounds without
    progress: a net it can't fix (400um of met1 straight on an SRAM pin) used up all memory. A buffer beside the pin fixed that net.
27. **Hand-placed cells must be on the sites** (every 0.46um). Two were 0.10 and 0.22um off. Router, LVS and timing did not notice; KLayout's
    device layers did, with 14 violations. `routed_edits.tcl` and `check_neighbours.py` check it now.
28. **Supply drop with real supply points** (item 23) is `asic/flow/supply_drop.sh`: 32mV on each rail at 185mW.
29. **Remove gates nothing reads.** OpenLane puts a buffer behind every second name of a signal (`SYNTH_DIRECT_WIRE_BUFFERING`), also when nothing
    reads it: 5,033 buffers, and with the gates behind them 7,892, 3.4% of the logic. `r11` has them too. Turning the setting off leaves `assign` lines, which
    OpenLane then refuses. So `RiscvCpu.TidyPlacement` and `RiscvCpu.RemoveUnreadGates` take them out of the placed design and clear the route guides of
    nets left with one pin (`DRT-0222` otherwise).
30. **Tidy the placement after timing repair** (`RiscvCpu.TidyPlacement`, before global routing): OpenROAD's `improve_placement`, half a minute, registers and clock cells fixed. Repairs add
    thousands of cells wherever there is room. Tracks over the limit in a quick route went from 195 to 49, planned wire fell by 5%.
    Spreading a crowded spot by pin count made it worse (1,657).
31. **Leave out the diodes before routing, and fix antennas under the finished wires.** `repair_antennas` deletes the whole wire of each violating net:
    253 of 367 minutes on the first try, and it turned 0 violations into 81. Diodes placed under the wires left 120 of 1,950 nets for it, in 42 seconds, and both reached 0.
    It is the step `RiscvCpu.DiodesUnderWires` (`diodes_under_wires.py`), between the routing and the old repair. Needs the free sites, so before filler; made for sky130.
32. **A cut-out of the crowded area shows how hard it will be,** but not whether it ends at 0: 1,099 violations after 6 passes there, and the full routing was clean in 65 minutes.
33. **Look at long steps every 15 minutes.** Found that way: a global route retrying one spot, and KLayout stuck for 25 minutes at a rule that takes
    2 seconds (it passed when started again). OpenROAD's log lags by 8KB, so a quiet log alone means nothing.
34. **A search can use up hold margin for nothing.** The second round gained no speed and took hold from +0.071 to +0.030ns. It was dropped.

**Clock gates and `-balance_levels`:** with clock gates in the design, the CTS step
could balance levels across them. It added 2,312 buffers and 51uJ per inference
(18% on top of the chip's energy) and gained nothing. It is off by default in
`run_accel.sh` (`CTS_BALANCE=0`); in `cts_sram.tcl` itself, without that variable, it
is on when there are clock gates. `c9` has none.

**Clock gate at the root (2026-12-29).** `riscv_soc.u_clk` gates the whole core clock. `clock_tree.tcl` finds such a switch
and builds the tree from its output. The clock takes 7 to 8ns to the registers (cold slow corner), so the 11 flip-flops before the
switch would be that much early: the 6 synchronizer flip-flops that feed the core get their clock through 31 small buffers, to 0.1ns
of the tree's median; `clk_on` and `clk_tail` stay early, next to the switch. Still to check after routing: hold in all four
corners from the synchronizers, and setup from `ld_ack_t` back to `clk_on`.

**Memory:** Magic takes about 7 to 8.5GB on this chip, KLayout's metal rules 10GB. Two at once ran out of 15GB.
The precheck's output-enable check and LVS each run Magic: when it is killed they say only `FAIL (stat=5)`, on a
cut-off netlist. LVS takes 2 hours, the output-enable check 20 minutes.

## 6. The accelerator

`docs/nn_accel.md`. New files `rtl/nn_accel.sv` and `rtl/nn_accel_port.sv`; the changes
to `core_pipelined.sv` and `riscv_soc.sv` are behind `ACCEL`, default 0. For the ASIC
define `NN_CLKGATE`. This branch also has a faster core built without `c13`'s code
(`docs/nn_accel.md`, "Layout with the faster core and sleep").
