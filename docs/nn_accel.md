# Neural-network accelerator (2026-12-26)

An INT8 accelerator for the chip's keyword-spotting network, on the data
memory's port: RTL, simulation, and sky130 layouts of the accelerator alone and
of the whole user area with it (80KB SRAM), first with core `c9`, then with a
faster core that sleeps while the accelerator works (**`j3`**).

**The final layout is `m9`** ("Final layout (`m9`)", next, 2027-01-01): 64 multipliers, 4KB + 64KB, 53,061 cycles and 93.7µJ per
keyword on the generated inputs, 53,880 and 89.7µJ on real clips. It has everything below that is marked "not in a layout", which was true for `r11` (2026-12-30). The sections after `r11`'s are the steps on the way, newest first. "Result" and the later layout and
power sections are about the 16-multiplier version.

## Final layout (`m9`, 2027-01-01)

From the routed design with its extracted wires, by the same rules as `r11`'s (5% variation allowance, 0.25ns clock uncertainty, OpenSTA 3.2).

| | `r11` (48KB data) | **`m9` (64KB data)** | |
|---|---|---|---|
| Keyword spotting, cycles, mean of 60 inputs | 53,153 | **53,061** | |
| Keyword spotting, energy, typical, 1.80V, 25C, with glitches | 99.2µJ | **93.7µJ** | 5.5% less |
| Visual wake words, cycles and energy, same conditions | doesn't fit | **162,800, 221µJ** | |
| Shortest cycle, slow, 1.60V, -40C | 13.89ns (72.0MHz) | **13.12ns (76.2MHz)** | 6% faster |
| Shortest cycle, slow, 1.60V, 100C | 11.98ns (83.5MHz) | **11.60ns (86.2MHz)** | 3% faster |
| Typical, 1.80V, 25C | 125MHz, the SRAM's limit | 125MHz, the SRAM's limit | |
| Hold, worst of the four corners | +0.024ns | **+0.071ns** | |
| Logic area (without fill and taps) | 1.19mm² | **1.14mm²** | 4% less |
| SRAMs | 1.90mm² | 2.02mm² | one block more |
| Idle power, core stopped, 100MHz supplied | 0.55mW | 0.53mW | |

- **Where the gain comes from:** 7,892 gates that nothing read are gone, the placement was tidied after the timing repair (planned wire 8.94 to 8.25m), and
  2,659 antenna diodes instead of 11,689 (docs/handoff_layout_flow.md, items 29 to 32).
- **What limits the clock now:** one path through the multipliers' adder tree. Without it the cycle would be about 12.9ns; the search found no cheap way.
- **Energy by part,** keyword spotting: data path logic 48%, SRAMs 24%, registers 16%, clock 12%.

| Check | Result |
|---|---|
| Final netlist, 3 random power-up states: keyword spotting (4 inferences) and visual wake words (1 image) | 0 wrong |
| The same with one altered gate, twice | both fail, as they must |
| Slew and load limits, 4 corners; routing; antennas | 0 violations |
| Layout against netlist (`fast_lvs.py`) | match: 460,027 cells, 97,877 nets |
| SRAM supply contacts on the real GDS | 5,355 checked, 0 findings (1,173 with planted errors) |
| KLayout, device layers | 0 violations |
| Magic, all rules | 140 `nwell.5a`, all inside the vendor's SRAMs, 0 outside |
| Supply drop, four supply points on the ring, 190mW | 31mV on each rail |
| ChipFoundry's precheck, run locally, nothing submitted | all 15 required checks pass, its own LVS included; its optional Magic DRC was skipped (Magic run separately, above) |
| Both networks in the whole Caravel chip (RTL) | 0 wrong (docs/design-notes.md, 2026-12-31) |

The precheck's LVS log also warns about 2,150 floating gate inputs (1,898 for `r11`). All are inputs fed by an SRAM output, and the SRAMs are black boxes there: counted per
cell type from the final netlist, the numbers agree for every type, and no gate input lacks a driver. It also lists the SRAMs as a hierarchy difference, as for `r11`.

**To repeat it:** the last two edit rounds are `asic/caravel_wrapper/routed_edits_accel64_1.txt` and `_2.txt`. The steps before them (unused gates out, placement tidied, diodes under finished
wires) are in the flow since then (`run_accel.sh`, docs/handoff_layout_flow.md items 29 to 31). A new run follows the same recipe but need not give the same layout,
and the edit files fit only `m9`'s.

## Partial sums (2026-12-30, after the final layout)

**In the RTL and simulated, not in a layout: `r11` does not have it.** Asked for by the user: the accelerator took rows of at most 64 inputs, because
a sum always started from the bias and ended in the rounding. Now an operation can start from saved sums, and save them instead of rounding. A
row of any length is a chain of operations of up to 64 inputs each. Layers that need it: 1x1 convolutions with more than 64 input channels,
full 3x3 convolutions with more than 7, large fully connected layers.

| | Before | With partial sums |
|---|---|---|
| Anomaly detection, core cycles per input | 1,502,000 (on the core) | **5,000** (8 at a time, 83% of the multipliers) |
| Keyword spotting, mean of 60 inputs | 53,153 | **53,153** |
| Accelerator, synthesized | 0.665mm² | 0.673mm² (+1.2%) |
| Slowest path before layout, 1.60V, 100C | 10.58ns | 10.61ns, the same path |
| Keyword spotting's energy before layout | 52.7µJ | 53.0µJ (+0.5%) |

- **How:** the sums are 24 bits, 8 of them (one per row) in 3 beats of memory. Port B loads the next channel's 3 beats while this channel's 8
  weight beats run, and writes 3 finished ones: with 64 inputs per operation that fits beside the weights without a pause. The loaded sums go into the
  registers that held the bias, now one per row (168 more flip-flops); saving reads the registers in front of the rounding. No new adder.
- **What it costs in use:** each operation reloads its inputs (64 cycles for 8 pixels), 11% of the time with 64 output channels. Sums take 1.5KB for 8 pixels and 64
  channels. The mode without pauses ("roll") is off for such operations.
- **Data layout:** each operation reads its inputs from consecutive memory, so data lies in blocks of 64 channels, one after the other (`bench/ad/ad_accel.py`).
- **Tests** (`sim/run_nn_accel.sh`): random operations that load, save or do both, alone and in chains, at random core traffic: 12,114 operations in 4,800 tests, all right;
  also with the clock gates and latches of the chip, the FPGA variant and `NN_SLOW_CHECK`. Seven planted faults are all caught. Anomaly detection equals
  TensorFlow Lite's 5,120 output bytes on the whole user design.

## A gap between input rows (2026-12-31, after the final layout)

**In the RTL and simulated, not in a layout.** Word 6 of a matmul operation says how many bytes lie between the end of one row's inputs and the start of the
next one's: 0 as before, positive to skip pixels (stride 2), negative for overlapping rows. So one operation takes 3 columns of a 3x3 kernel straight from the
feature map; before, a layer with 16 channels took one operation per column, and its saved sums cost three times the memory accesses of its weights.

| | Before | With the gap |
|---|---|---|
| Image classification, cycles (`bench/nets/`, from measured layers) | 693,000 | **368,000** (53% of the multipliers) |
| Keyword spotting, mean of 60 inputs | 53,153 | **53,153**, 0 outputs wrong |
| Accelerator, synthesized | 0.6732mm² | 0.6735mm² (+0.05%) |
| Slowest path before layout, 1.60V, 100C | 10.61ns | 10.66ns, the same path |
| Keyword spotting's energy before layout | 53.0µJ | 53.0µJ |

- **How:** the input address counter adds this number once at the end of each row; no new registers. It works with saved sums and in the mode without pauses.
- **Tests:** 4,800 random operation lists (11,929 operations) on the real structure, and 920 more with the slow-path check, the FPGA variant and the chip's clock gates; three planted faults are caught.
  Also run again: keyword spotting over the bus, anomaly detection, the clock switch, WFI, and riscv-arch-test (47 of 52, as before). So does the simulation of the whole
  Caravel chip: one input, no output wrong, 58,967 cycles.

## Weights stay, pixels stream: narrow layers (2026-12-31, after the final layout)

**In the RTL and simulated, not in a layout.** Visual wake words used 24% of the multipliers. Of its 254,753 cycles, 73,000 were waiting for a set
of sums to be done before the next could start, 7 cycles for layers with 1 cycle of multiplications.

| Visual wake words, 4KB + 64KB | Before | Now | |
|---|---|---|---|
| Cycles per image | 254,753 | **162,800** | **1.56x faster** |
| Multipliers at work | 24% | 37% | |
| Energy per image, before layout | 173µJ | **137µJ** | -21% |
| Data memory accesses (8 bytes a time) | 235,000 | 182,000 | -23% |
| Logic, synthesized (`soc_sta.sh`) | 0.9020mm² | 0.9063mm² | +0.5%; +0.15% with the memory |
| Slowest path before layout, 1.60V, 100C | 10.76ns | 10.76ns | the same path |

**So 1.56x the speed per area.** Keyword spotting gains nothing and loses next to nothing: 224,823 cycles for 4 inputs, was 225,179 (-0.2%); 53.2µJ, was
53.0µJ (+0.5%, less than the sampling error).

Four changes, with the cycles left after each:

1. **Sets follow each other every 2 cycles** (249,000 to 215,000, a few gates): a set no longer waits for the one before to land, only for a place to go.
   Before, that was so only for rows of 32 inputs or more.
2. **Swapped order** (descriptor bit 26): the operand buffer holds the weights of 8 channels, and the pixels stream past. A set of sums is then a whole output
   beat, instead of one byte of 8 beats, so nothing waits for 7 other channels. Weights and parameters are read once per 8 channels, not once per 8 pixels. It uses the
   depthwise mode's way out of the requantizers; new are one bias per row and an output counter. `vww_model.py` takes it where it is faster.
3. **Depthwise strips run along their long side**: the strips are 1 to 4 rows high, and the hardware reuses inputs down a column. With rows and columns exchanged in
   the operation, and the kernel turned, it reads 24,000 beats instead of 38,000. No hardware.
4. **The first layer without saved sums**: the image lies in memory so that a 3x3 kernel's inputs are one piece of 48 bytes. 3 of the 9 rows are there twice, copied by the
   accelerator. The image buffer now has an 8KB block of its own, so both ports work at once. 2 to 4 together: 215,000 to 157,000. No hardware.

- **A fault found on the way**, in the old design too, `r11` included: when the last group of pixels has fewer than 8, the check for "may the next set come?" ignored rows
  that the group does not use, but the requantizer waits for them. With the core using the memory heavily at that moment, a set could be overwritten. Fixed, with less logic. It never
  showed in the old design's random tests, only with the faster pace. Keyword spotting on `r11` is not affected: its timing does not depend on the input,
  and a built-in check for exactly this stayed silent in all its simulations. Other programs for `r11` should let the core sleep while the accelerator works.
- **Tests:** 4 x 1,200 random operation lists with 1,240 swapped operations, 650 with 16 banks, and the FPGA, slow-path and clock-gate variants; 60 photos, 0 outputs wrong; keyword
  spotting with both memories; anomaly detection, layers, clock switch, 60 programs with sleep. On the synthesized gates, keyword spotting and two photos: 0 wrong. Four
  planted faults are caught. riscv-arch-test was not run again: the core did not change.
- **Simulating the latches:** a set can now land at the edge at which the requantizer reads the one before. In hardware that is an ordinary register-to-register path, covered by the
  timing check; in a simulation without delays it was a race, and gave wrong outputs. The latch models now change when their clock falls. With a delay of 0.1ns instead, the failing
  test passes as well.

## Final layout (`r11`, 2026-12-30)

From the routed design with its extracted wires; the same rules for both layouts (5% variation allowance, 0.25ns
clock uncertainty, OpenSTA 3.2, `asic/flow/signoff_sta.sh`).

| | `y3` (2026-12-28) | **`r11`** | |
|---|---|---|---|
| Cycles per inference, mean of 60 inputs | 82,564 | **53,153** | 1.55x fewer |
| Shortest cycle, slow, 1.60V, -40C | 13.95ns | **13.89ns (72.0MHz)** | |
| Shortest cycle, slow, 1.60V, 100C | 12.16ns | **11.98ns (83.5MHz)** | |
| Shortest cycle, typical, 1.80V, 25C | under 8.0ns | **under 8.0ns: 125MHz, the SRAM's limit** | |
| Hold, worst of the four corners | +0.016ns | **+0.024ns** | |
| Logic area (without fill and taps) | 1.12mm² | **1.19mm²** | 6% more |
| SRAMs | 1.90mm² | **1.90mm²** | |
| **Speed per area**, logic and SRAMs, same clock | 1 | **1.52** | |
| Energy per inference, typical, 1.80V, glitches left out | 96µJ | 83.5µJ | 13% less |
| **The same with glitches** | not measured | **99.2µJ** | |
| Time per inference at -40C, 1.60V | 1.15ms | **0.74ms** | |
| Power while computing at 71.5MHz | 80mW without glitches | 131mW (110mW without) | |
| Idle power, core stopped, 100MHz supplied | 31.0mW | **0.55mW** | |

- The energy is of one simulated inference, 54,185 cycles with its start and end. Data path logic 42%, SRAMs 27%,
  registers 18%, clock 14%, without glitches.
- **Glitches add 19%** (15.8µJ, nearly all in the data path logic, then 51% of the total). Gates switch 1.49 times as often as with no
  delays. `asic/power/glitch_sim.cpp` replays the 4,950 recorded cycles with every gate's and wire's delay from the layout. Checks:
  each of 102,774 nets ends every cycle at the recorded value, and the same tool without delays gives 155.4mW where the
  usual method gives 155.9mW. A pulse shorter than the gate's own delay is dropped, and one that survives counts as a full swing.
- **The logic grew,** although it was estimated smaller than the version before it: 0.89mm² synthesized, 1.19mm² with the clock tree,
  buffers and diodes. Layout also takes back part of the energy estimate (52.7µJ).
- The edits after the first routing are `asic/caravel_wrapper/routed_edits_accel_1.txt` to `_6.txt`
  (`docs/handoff_layout_flow.md`, items 21 and 24 to 27).

| Check | Result |
|---|---|
| Final netlist runs keyword spotting, 3 random power-up states, 4 inferences each | 0 wrong, 225,179 cycles as in RTL |
| The same with one altered gate, twice | both fail, as they must |
| Slew and load limits, 4 corners | 0 violations |
| Routing, antennas | 0 violations |
| Layout against netlist (`fast_lvs.py`) | match: 461,040 cells, 103,874 nets |
| SRAM supply contacts on the real GDS | 5,040 checked, 0 findings (1,104 with planted errors) |
| KLayout, device layers | 0 violations |
| Magic, all rules | 132 `nwell.5a`, all inside the vendor's SRAMs, 0 outside |
| Supply drop, four supply points on the ring, 185mW | 32mV on each rail; in proportion, 40mV at the 229mW that 125MHz takes with glitches |
| ChipFoundry's precheck, run locally, nothing submitted | all 15 required checks pass, its own LVS included; its optional Magic DRC was skipped (Magic run separately, above) |
| Keyword spotting in the whole Caravel chip (RTL) | 0 wrong, 58,967 cycles for one input, as on the design alone |

## Fewer pauses, and depthwise by sliding (2026-12-29)

Two changes to when the same multipliers get their data. Kept because speed per area went up and energy per
inference did not.

- **Matmul without pauses ("roll", 64 pixels and 64 channels or more).** All 8 rows used to stop for 64 cycles to load
  their next pixels after every 512. Now the weights go round and round, and row r changes pixel when channel
  group r comes by. Its next inputs are read on port B over the old ones, each beat after its last use, so
  no second buffer is needed. The cost is some idle rows at the start and end of a layer.
- **Depthwise slides down the map.** Two output columns at a time, with the up to 4 output rows that an input row
  belongs to in progress together. An input is read 1.8 times instead of 2.7. The accumulators and result
  registers are the ones there already. The next group's weights are read without waiting for the last results.

| Mean of 60 inputs | `y3` | 2026-12-28 | **Now** | Now against 12-28 |
|---|---|---|---|---|
| Cycles per inference | 82,564 | 60,855 | **53,134** | **1.15x faster** |
| Outputs wrong | 0 of 720 | 0 of 720 | **0 of 720** | |
| Multipliers at work, whole inference | 50% | 67% | **77%** | |
| Chip logic, synthesized (`soc_sta.sh`) | 0.834mm² | 0.927mm² | 0.930mm² | +0.3% |
| Slowest path in the slow corner before layout | 10.69ns | 10.81ns | 10.30ns, in the core | no worse |
| Energy per inference before layout, typical, 1.80V | 62.1µJ | 57.7µJ | **55.5µJ** | 4% less |

Synthesis moves by a few percent from run to run, so the 10.30ns is not a gain to count on.

| Multipliers at work | 2026-12-28 | Now |
|---|---|---|
| Pointwise layers | 87% | 94% |
| First convolution | 69% | 74% |
| Depthwise layers | 29% | 43% |

What is left (first input, 54,073 cycles): depthwise 5,000 cycles, where the four requantizers are now the limit
(2,000 cycles per layer at the least, of 2,205); the core on its own 3,200; the first convolution 1,800, mostly the core using the memory;
the pointwise layers 1,900; pooling and the last layer 1,200.

- **Given up:** depthwise with more than 4 kernel rows *and* more than 4 output rows. Pooling a whole map to one row still
  works. The simulation reports an error for the other shapes.
- Descriptors and programs are the same as on 2026-12-28.
- **Tests:** 6,009 random operations against the model, 426 of them long enough for the new mode; the clock-gated, FPGA,
  fast-simulation and `NN_SLOW_CHECK` variants; keyword spotting on the synthesized gates and over Wishbone. Five deliberate faults
  in the new logic are all caught. One, leaving out the wait for freshly read inputs, was at first missed; the test now
  makes more of the short rows where it matters. The whole Caravel chip was not simulated again.

## Idle power (2026-12-29)

`IDLE=1 asic/power/chip_power.sh <run dir>`, on `y3`'s final netlist and extracted wires (typical, 1.80V, 25C), user area only:

| Doing nothing, at 100MHz | Clock tree | Flip-flops | SRAM | Total |
|---|---|---|---|---|
| Core stopped by the firmware (`run` = 0) | 18.9mW | 11.5mW | 0.6mW | **31.0mW** |
| Core in an endless loop | 13.4mW | 3.6mW | 16.0mW | **33.0mW** |
| Clock stopped: leakage | | | | **0.001mW** |

**Stopping the core does not stop its clock.** It is even held in reset with the accelerator's clock gates open. So 310pJ go into every idle
cycle, about a quarter of a busy one. Listening all the time, 50 inferences per second (86µJ each, `y3`'s layout energy scaled by the estimates above):

| Core clock | Busy | Inferences | Idle | Total |
|---|---|---|---|---|
| 125MHz | 2% | 4.3mW | 37.9mW | **42mW** |
| 10MHz | 27% | 4.3mW | 2.3mW | **6.6mW** |
| 5MHz | 53% | 4.3mW | 0.7mW | **5.0mW** |
| any, clock stopped while idle (needs a clock gate at the root) | | 4.3mW | about 0 | **4.3mW** |

So for this use the idle clock matters far more than anything left in the accelerator. A slow clock needs no change to the
design if Caravel can supply it (not checked).

**With the clock gate** (`riscv_soc.sv`, `docs/caravel_soc.md`), on the synthesized gates (`asic/power/idle.sh`, no layout wires, 100MHz):

| | Without | **With** |
|---|---|---|
| Core stopped by the firmware | 20.9mW | **0.21mW** |
| Core in an endless loop | 24.2mW | 24.2mW |
| Energy per inference | 55.5µJ | 55.5µJ |
| Chip logic (`soc_sta.sh`) | 0.930mm² | 0.931mm² |

What is left is the side on Caravel's bus clock (at 25MHz here) and the 11 flip-flops before the gate. If wires add as much as they did in
`y3` (1.5 times), listening at 125MHz takes about 4.6mW instead of 42mW. The firmware must stop the core
(`run` = 0) between inferences; a program left spinning saves nothing. In whole-Caravel simulation `soc_smoke`
passes with the gate. Keyword spotting hung there, because of the simulation, not the design:

- With padding, the sliding depthwise reads a row past its input, with weight 0. That memory may never have been written. The gates
  make 0 x unknown 0; Icarus Verilog's `*` makes it unknown, and the program then never ended. The
  `NN_FAST_SIM` multiplier now gives 0. With 40 random power-up states of all registers and memories (Verilator, whole user
  design) every run had 0 outputs wrong in the same 58,945 cycles.
- With this multiplier the whole-Caravel run passes: one input, 0 outputs wrong, 58,945 cycles, as on our design alone.

Caravel's own circuits and the pads are not in any of these figures, and leakage grows with temperature.

## Using the multipliers better (2026-12-28, after `y3`)

The 64 multipliers of `y3` do work in half of the cycles. Counted in simulation, 2,619,968
multiplications in one inference are 40,937 cycles of all 64; it takes 82,564. Where the accelerator's
74,169 busy cycles went, besides multiplying: writing results 9,003, reading parameters 5,456, loading
the operand buffer 5,021, waiting for a requantizer 4,192. The core prepared patches and did the softmax
in another 8,500, with the accelerator idle.

Cycles per inference after each step (mean of the same two inputs), nothing wrong at any step:

| Step | Cycles |
|---|---|
| `y3` | 83,720 |
| Software: the core lays out the first layer's patches while the accelerator already works on them; faster softmax | 78,382 |
| Second memory port: results and parameters go to another pair of SRAMs than the weights, in the same cycle | 73,446 |
| Linker script that puts weights, inputs and outputs of each layer in different pairs | 70,215 |
| Four requantizers instead of two | 61,557 |
| Accelerator started 4 input rows earlier | **61,317** |

| Mean of 60 inputs | `y3` | **Now** | |
|---|---|---|---|
| Cycles per inference | 82,564 | **60,855** | **1.36x faster at the same clock** |
| Outputs wrong | 0 of 720 | **0 of 720** | |
| Multipliers at work, whole inference | 50% | **67%** | |
| Accelerator alone, synthesized | 0.598mm² | 0.680mm² | +14% |
| Chip logic, synthesized (`soc_sta.sh`) | 0.834mm² | 0.927mm² | +11% |
| Logic and SRAMs | 2.73mm² | 2.83mm² | +3.4% |
| **Speed per area**, logic and SRAMs | 1 | **1.31** | |
| Speed per area, accelerator alone | 1 | 1.19 | |
| Slow corner before layout, 1.60V, 100C | 10.69ns | 10.81ns | |
| Energy per inference before layout, typical, 1.80V | 62.1µJ | **57.7µJ** | 7% less |
| Power at the same clock | 1 | 1.28 | the work is done in less time |

- **The clock should not suffer, but only a layout will tell.** The 10.81ns path is an adder in the core that did not change;
  synthesis happened to build it from smaller cells this time. The paths that did change, into the SRAMs,
  are at 8.3ns (`y3`'s RTL: 8.7ns); the write masks went from 6.8 to 7.2ns, the write enables from 3.3 to 5.2ns.
- **The four requantizers were weighed on their own:** 12% fewer cycles (1.14x faster) for 13% more accelerator area, 3% of
  logic and SRAMs. So a gain for the chip, about even for the accelerator alone.
- **Where the multipliers are still idle:** pointwise layers use 87% of them, the first convolution 69%,
  depthwise 29%. In depthwise, 48 at most have work (3x3 kernel), and 8 results
  come out for every few cycles of it. More would need more hardware for a fifth of the time.
- **The program and the netlist must match.** The descriptor has a separate parameter address now, so the
  programs from before do not run on this version, and today's do not run on `y3`.
- **A timing assumption in software:** the core lays out patches at a fixed lead on the accelerator, without
  checking. The testbench checks every word: none read too early, the closest 115 cycles after it was written.
  The core and the accelerator share one clock and neither waits for anything else, so this margin is
  the same on the chip.

## Earlier layout with 64 multipliers (`y3`)

Everything from the routed design with its extracted wires. Both layouts timed by the same rules:
5% variation allowance, 0.25ns clock uncertainty, OpenSTA 3.2 (`asic/flow/signoff_sta.sh`).

| | 16 multipliers (`j3`) | **64 multipliers (`y3`)** | |
|---|---|---|---|
| Cycles per inference, mean of 60 inputs | 247,435 | **82,564** | 3.0x fewer |
| Shortest cycle, slow, 1.60V, -40C | 14.40ns | **13.95ns (71.7MHz)** | |
| Shortest cycle, slow, 1.60V, 100C | 12.15ns | **12.16ns (82.2MHz)** | |
| Shortest cycle, typical, 1.80V, 25C | | **under 8.0ns: 125MHz, the SRAM's limit** | |
| Hold, worst of the four corners | fails, -0.97ns | **passes, +0.016ns** | |
| Logic area (without fill and taps) | 0.70mm² | **1.12mm²** | |
| SRAMs | 2.38mm² (20) | **1.90mm² (16)** | |
| Logic and SRAMs | 3.08mm² | **3.03mm²** | |
| **Speed per area** (same clock) | 1 | **3.05** | |
| **Energy per inference**, typical, 1.80V | 154µJ | **96µJ** | 38% less |
| Time per inference at 71.7MHz | 3.45ms | **1.15ms** | |
| Power while computing at 71.5MHz | | 80mW | |

- The energy is of one simulated inference on the final netlist and wires, 85,320 cycles with its
  start and end; 1,125pJ per cycle. Data path logic 39%, SRAMs 25%, registers 19%, clock 17%.
- `j3` passes hold under the rules it was signed off with (no variation allowance, not at -40C).
- 13.95ns at -40C needed three rounds of edits on the routed layout
  (`docs/handoff_layout_flow.md`, item 21; the edits are in commit 26fe420, `asic/caravel_wrapper/routed_edits_accel_*.txt`).
  The first routing gave 14.37ns.

Checks on the final layout:

| Check | Result |
|---|---|
| Final netlist runs keyword spotting, 3 random power-up states, 4 inferences each | 0 wrong, 407,994 cycles as in RTL |
| The same with one altered gate, twice | both fail, as they must |
| Slew and load limits, 4 corners | 0 violations |
| Routing, antennas | 0 violations |
| Layout against netlist (`fast_lvs.py`) | match: 857,885 cells, 101,500 nets |
| SRAM supply contacts on the real GDS | 5,040 checked, 0 findings (1,105 with planted errors) |
| KLayout, device layers | 0 violations |
| KLayout, metal layers | 0 violations (in the precheck) |
| Magic, all rules | 134 `nwell.5a`, all inside the vendor's SRAMs, 0 outside |
| Supply drop, four supply points on the ring, 178mW | 28mV on each rail |
| ChipFoundry's precheck, run locally, nothing submitted | all 15 required checks pass, its own LVS ("Circuits match uniquely") included |

The precheck's optional Magic check was not run (off by default; it fails on the vendor's SRAM alone, see `j3`).
Its LVS log notes "possible errors CVC 4": 1,460 gate inputs without a visible driver. All 532 cells named there
are fed directly by an SRAM data output, and the SRAMs are black boxes in that check.

## The 64-multiplier RTL, and its estimates before layout

| | `j3` (laid out) | 64 multipliers, first version | **Leaner, 48KB data memory** |
|---|---|---|---|
| Cycles per inference, mean of 60 inputs | 247,435 | 82,610 | **82,564** |
| Outputs wrong | 0 of 720 | 0 of 720 | **0 of 720** |
| *Estimates before layout:* | | | |
| Accelerator alone | 0.27mm² | 0.85mm² | **0.62mm²** |
| Chip logic without SRAM | 0.47mm² | 1.06mm² | **0.83mm²** |
| SRAMs | 2.38mm² (20) | 2.38mm² (20) | **1.90mm² (16)** |
| Logic and SRAMs | 2.85mm² | 3.44mm² | **2.74mm²** |
| Slow corner, 1.60V, 100C | 10.3ns | 10.5ns | **10.7ns** |
| Energy per inference, typical, 1.8V | 101µJ | 70µJ | **61µJ** |
| **Against `j3`:** speed at the same clock | 1 | 3.0 | **3.0** |
| speed per area, accelerator alone | 1 | 0.96 | **1.3** |
| speed per area, logic and SRAMs | 1 | 2.5 | **3.1** |
| energy per inference | 1 | 0.70 | **0.61** |

(8 pixels and 32 multipliers on the 32-bit memory took 157,608 cycles, accelerator 0.45mm².)

- **The first 64-multiplier version only traded area for speed:** the accelerator alone got
  slightly worse per area. The leaner one does the same work in the same cycles with 26% less
  accelerator area (0.87 to 0.64mm² synthesized alone):
  - the library's own full adders in Dadda trees (`nn_heap`), and carry chains of one
    inverting gate per bit (`nn_rca`, `nn_accadd`) where the parallel-prefix adder was
    faster than needed;
  - latches instead of flip-flops for what is written rarely (`nn_lat`: operand buffer,
    parameters, results waiting for the requantizer);
  - the library's 4-to-1 multiplexers, and only the inputs each requantizer can need;
  - one bias multiplexer for all rows, selected a cycle early.
- **48KB data memory with `ACCEL`** (12 SRAMs, still 64KB without). Keyword spotting uses
  44KB. Addresses 0xC000-0xFFFF show the last 16KB again, so the mailbox, doorbell and halt
  addresses are unchanged; about 4KB is left for other programs' extra data.
- **Not done: half the depthwise hardware.** From the measured areas it would save about 12%
  of the accelerator and cost about 11% more cycles: nothing per accelerator area, a loss
  for the whole chip.
- **Energy after layout** is 96µJ, against 61µJ estimated before it (`j3`: 154 against 101).
- **Power goes up** although energy goes down: the work is done in a third of the time (719pJ
  per cycle against 403 in the estimates).
- **Two-cycle paths:** the operation's settings, the parameters and the operand latches
  are first used at least two cycles after they change, and the constraints say so. Simulating with
  garbage in the first of those cycles (`NN_SLOW_CHECK`) gives the same results on the random
  operations and on 60 inputs; one cycle more of garbage fails.
- The core is unchanged: CoreMark/MHz 2.63 (-O3; 2.45 with -O2), same cycles on every random program.

### Lower supply voltage

Nothing in the design changes; it is a choice at sign-off and on the board.

- **Caravel:** the user area has its own supply pin (`vccd1`), joined to the 1.8V supply only on
  the board, by a jumper (J3 on the development board) whose trace can be cut. Caravel's
  documented 1.62V minimum is for `vccd`, the management side, which stays at 1.8V.
  `vccd1` is described only as "1.8V", so **ChipFoundry has to confirm a lower one.**
- **Energy at 1.55V nominal:** 0.74 of 1.8V's by the square of the voltage (at 1.40V the
  vendor's SRAM file says 0.52, better than the square's 0.60). So about 70µJ against
  `j3`'s 154µJ: 2.2 times less, if the layout scales as above.
- **Speed**, with the supply 10% low (1.40V), slow chip, before layout: 15.7ns (64MHz) at 100C,
  22.6ns (44MHz) at -40C, with the vendor's 100C SRAM file, the only one for 1.40V. At
  1.60V: 10.7 and 12.1ns. Allowing for the 8% that
  `j3` lost in layout, an inference would still be about 2.0 times faster than `j3`'s at 1.60V
  at 100C, and about 1.6 times at -40C.

Where the cycles go (first inference):

| Step | Cycles |
|---|---|
| 4 pointwise convolutions | 45,000 |
| 4 depthwise convolutions | 19,600 |
| First convolution | 8,000 |
| CPU: lay out the input patches; softmax, store the result | 8,500 |
| Average pool, fully connected | 1,500 |

## Result

MLPerf Tiny keyword spotting on the chip's configuration (16KB + 64KB SRAM
banks), RTL simulation, cycles from "input ready" to "12 outputs stored":

| | Cycles per inference | At 87.7MHz | At 125MHz | Speedup |
|---|---|---|---|---|
| CPU, existing code (`bench/kws/kws.c`, -O2) | 37,428,582 | 427ms | 299ms | 1 |
| CPU, same code at -O3 | 29,783,697 | 340ms | 238ms | 1.26 |
| CPU, hand-tuned inner loops (new) | 19,178,790 | 219ms | 153ms | 1.95 |
| Accelerator, core `c9` polling | 249,011 | 2.84ms | 1.99ms | 150 |
| **Accelerator, new core asleep meanwhile** | **247,435** | **2.75ms** at 89.8MHz | **1.98ms** | **151** (78 against the tuned CPU code) |

- Final layout: **89.8MHz guaranteed** (slow corner), 125MHz typical (the SRAMs'
  limit). With core `c9`: 87.7MHz. `runs/c9`, the same core without the
  accelerator, guarantees 71.5MHz.
- **154µJ per inference** for the whole user area, typical, from the final layout
  (282µJ with core `c9`, which polls instead of sleeping).
- The unpushed PC version (`c13`, with 4-way INT8 dot-product instructions)
  takes 1,510,685 cycles, from that session's records: the accelerator needs
  **6.1 times fewer**.
- Outputs are bit-exact: 60 inferences, all 720 outputs as expected. Four of
  the inputs are TFLite's own vectors; the rest are synthetic (noise, smooth,
  low-contrast and flat inputs), with expected values from `kws.c`, which
  matches TFLite. So the published accuracy (90.10% / 91.62%) carries over. The
  4,890 real clips were not rerun through the accelerator.
- The first row is the documented run, reproduced here to the cycle
  (149,714,328 for four). The new harness gives 38,012,550 for the same code.

Where the cycles go (first inference of the 247,211-cycle version, rounded; the
timing changes since then add 1,800 cycles, spread over the operations):

| Step | Cycles | Share |
|---|---|---|
| 4 pointwise convolutions | 164,400 | 67% |
| 4 depthwise convolutions | 42,700 | 17% |
| First convolution | 28,000 | 11% |
| CPU: lay out the input patches | 5,700 | 2% |
| CPU: softmax, store the result | 3,400 | 1% |
| Average pool, fully connected | 2,900 | 1% |

2.62M multiply-accumulates: 10.5 per cycle on average, out of 16.

The first version took 282,611 cycles. It computed one depthwise output pixel
at a time, using 4 of the 16 multipliers.

## How it works

```
 core (EX) ──────────────┐
                         ├─ dmem_banked (48KB, one port: 32 bits for the core, 64 for the accelerator)
 loader ──┐              │
          ├─ second leg ─┘   used when the core makes no access
 nn_accel ┘
   sequencer ─ 512-byte operand buffer ─ 8x8 multipliers ─ 64 accumulators ─ 4 requantizers
```

Files: `rtl/nn_accel.sv` (the accelerator; its header defines the descriptor
and weight-stream formats), `rtl/nn_accel_port.sv` (the port sharing).

- **It uses the existing data memory,** so it adds no SRAM. The core always
  has priority and never waits.
- **8 bytes per access.** The 12 data SRAMs form 6 pairs, and consecutive words
  alternate between the two SRAMs of a pair (`WIDE` in `sram_banks`, on with `ACCEL`).
  The accelerator reads both at once, and in the same cycle can write results or read
  parameters in another pair (second port); the core still reads one word. Programs do
  not see the difference, but testbenches that look into the SRAMs do.
- **No logic is added to the core's address and data paths.** `dmem_banked`
  already had a second multiplexer leg for the loader, idle while the core
  runs. Only that multiplexer's select changes, from a static signal to one
  derived from two ID/EX register bits.
- **Two operations:**
  - *Matrix multiply:* 8 output pixels at a time; each 8 weights go to all
    eight, so one access per cycle feeds 64 multipliers. It covers
    pointwise, fully connected, and the first convolution once the CPU has laid
    out its patches.
  - *Depthwise:* 8 channels of a block of output pixels, 4 high and 2 wide.
    Each access serves every one of those pixels whose window covers it, so
    up to 48 multipliers are busy with a 3x3 kernel. It also does the average
    pool.
- **Requantization** is TFLite's, both rounding variants, four results per cycle.
- **It runs the whole network from one store.** The program writes
  `0xACCE0000 | descriptor address` to data address `0xFFBC` and sleeps or polls until
  that word reads 0. The accelerator reads its 11 descriptors itself.

Limits: depthwise needs stride 1 and an input zero point of -128 (any layer
after a ReLU); output channels must be a multiple of 8 (the last layer's 12 are padded
to 16); at most 64 inputs per output, in multiples of 8 (matrix multiply); addresses and
pitches are multiples of 8 bytes.

## Turning it on

`ACCEL` in `core_pipelined` and `riscv_soc`, **default 0: the chip is as
before**. The memory macros keep their hierarchical names, so the existing
placement file fits either way. For the chip: `WITH_ACCEL` in
`user_project_wrapper.sv`, set by `asic/caravel_wrapper/config_accel.json`.

## Layout of the whole user area (sky130)

`asic/caravel_wrapper/run_accel.sh`, core `c9` (master `7ad5432`), 20 SRAM
macros, the Caravel user area of 10.28mm²:

| | `c9` alone | With accelerator, 1st | 2nd | **3rd (final)** |
|---|---|---|---|---|
| Guaranteed (slow corner) | 71.5MHz | 86.4MHz | 86.4MHz | **11.40ns, 87.7MHz** |
| Typical | | 125MHz | 125MHz | **125MHz** (SRAM limit; logic alone 6.54ns) |
| Worst hold, all corners (after 0.25ns uncertainty) | 0.018ns | missed, 0.059ns | 0.012ns | **0.035ns** |
| Pins over the library's slew limit | | | 0 | **0** |
| Routing / antenna / power-grid violations | | | 0 / 0 / 0 | **0 / 0 / 0** |
| Energy per inference (typical) | | | 333µJ | **282µJ** |

The accelerator doesn't slow the chip. The gain over `c9` alone comes from the
flow (real wire load, repair after global routing at the slow corner,
`docs/handoff_layout_flow.md`), not from the accelerator; the same flow should
help the core without it, which was not tried. The slowest path is the
data memory's read (SRAM to its output register), then the core's paths into it.

Sign-off of the 3rd layout:

- **Function:** the final netlist runs keyword spotting over Wishbone
  (`bench/gls/run_accel_gls.sh`): 3 random power-up states, 4 inferences each, 0
  wrong, 1,091,881 cycles as in RTL. Two netlists with one altered gate both fail.
- **SRAM supply contacts** on the real GDS: 6,300 checked, 0 findings (1,381 with
  planted errors).
- **Design rules:** KLayout 0. Magic on the real GDS: 0 outside the SRAMs, 168
  reports inside them (below).
- **LVS:** netgen "Circuits match uniquely", 0 differences (95 minutes); the
  fast check agrees (813,967 cells, 79,625 nets, 20 seconds).

OpenLane still ends the run with an error: the overlaps below, and setup against
the 6ns that it was given as a target to push the tools (the chip needs 8ns at the
typical corner because of the SRAMs).

What Magic reports on these layouts and why it is not an error:

- About 130,000 "illegal overlaps" and 14,500 DRC reports on the simplified
  view: the SRAM's abstract covers its own supply pins, as for `c9`. The real
  GDS is the one that counts: `check_macro_contacts.py` for the SRAM contacts
  and Magic's full rules.
- On the real GDS, 168 reports of `nwell.5a`, all inside the 20 SRAMs. The
  vendor's SRAM alone gives the same outlines. ChipFoundry's required
  checks pass on `j3`, which has the same reports; their optional Magic check
  reports them (below).

6 pins are over the 1.2ns slew that the repair aimed for, worst 1.37ns; the
library allows 1.5ns.

## Layout with the faster core and sleep (`j3`, final)

Same floorplan, 20 SRAM macros, core at `eb44435`. All figures from the routed design:

| | Core `c9` + accelerator (`d3`) | **New core + accelerator + sleep (`j3`)** |
|---|---|---|
| Guaranteed (slow corner) | 11.40ns, 87.7MHz | **11.13ns, 89.8MHz** |
| Typical | 125MHz (SRAM limit) | **125MHz** (SRAM limit; logic alone 6.16ns) |
| CoreMark/MHz (-O3) | 2.29 | **2.63** |
| CoreMark at the guaranteed clock | 201 | **236** |
| Energy per inference (typical) | 282µJ | **154µJ** |
| Worst hold, all corners (after 0.25ns uncertainty) | 0.035ns | **0.008ns** |
| Pins over the library's slew limit (1.5ns) | 0 | **0** (54 over the 1.2ns aimed for, worst 1.43ns) |

**"Guaranteed" here means a slow chip at 1.60V and 100C, not the whole temperature
range.** Slow corner at -40C and 1.60V, checked later (2026-12-27) on the same layout:
13.39ns, **74.7MHz**, and one register (`_70646_`) misses hold by 0.167ns of the 0.25ns
margin (0.083ns left without it). To fix in the next layout: sign off at -40C as well. All
other layouts in this file, and `c9` and `c13`, were judged at 100C only.
**Timing checked again (2026-12-28):** OpenLane's timing tool left out part of the wires of 3,700 cells
(`docs/handoff_layout_flow.md`, item 19). With all wires: **11.32ns, 88.3MHz** at 100C; 13.39ns
at -40C as before; hold passes at the three corners of the table.
At a supply of 1.40V: 15.70ns (63.7MHz) at 100C, slow; about 24ns at -40C (with the 100C
SRAM file, the vendor has no cold one).

The core with sleep but without the other changes (`e4`, not signed off) gave
87.0MHz and 170µJ.

**What changed in the core** (each written from the ideas in `docs/design-notes.md`,
without `c13`'s code; its INT8 dot-product instructions are left out, the
accelerator does that work):

- *Sleep:* with `ACCEL`, `WFI` stops fetch until the accelerator is done.
- *Fewer cycles:* branch prediction at fetch, word loads one cycle earlier
  (`LOAD_FMT_WB`), a 14-bit PC.
- *Shorter paths:* split cycle counter, two-level SRAM bank decoder, a tree for
  the byte-write masks, parallel tag compare, the fetch bank decoded for both
  predictor outcomes, and registers of its own for the accelerator where it
  shared them with the core (sharing drew hold delay cells into core paths).

Sign-off, all on the final layout, with the same checks as `d3`:

- **Function:** the final netlist runs keyword spotting over Wishbone from 3 random
  power-up states, 4 inferences each, 0 wrong, 1,065,798 cycles as in RTL. Two
  netlists with one altered gate both fail.
- **SRAM supply contacts** on the real GDS: 6,300 checked, 0 findings (1,381 with
  planted errors).
- **Design rules:** KLayout 0; routing, antennas and power grid 0. Magic on the real
  GDS: 0 outside the SRAMs, the same 168 `nwell.5a` reports inside them.
- **LVS:** netgen "Circuits match uniquely", 0 differences; the fast check agrees
  (803,555 cells, 68,533 nets).

As with `d3`, OpenLane ends with an error: the overlaps on the SRAM abstract (above),
and setup and slew at the slow corner against its targets of 10.4ns and 1.2ns.

**ChipFoundry's precheck** (cf-precheck, run locally on `j3`; nothing was submitted):
all 15 checks required for this chip type pass, with the sky130 version ChipFoundry
pins (open_pdks `3e0e31d`). LVS ran on checker 1.3.8 (its LVS code is the same in
1.4.0), the other 14 on 1.4.0.

- LVS: "Circuits match uniquely". With the D inputs of two flip-flops swapped in the
  netlist it fails and lists both.
- LVS first failed: with the older open_pdks 1.0.471 of our layout flow, the antenna
  diode has other parameter names than in the checker, and good diodes looked
  mismatched. The layout did not change.
- The optional Magic DRC check (off by default) **fails**: 3,124 reports, 0 outside the
  SRAMs. All come from the vendor's SRAM:
  - 168 `nwell.5a`, 70 "can't overlap" and 60 `met1.7`: at the places the SRAM gives
    when checked alone.
  - 2,826 "diffusion width": no diffusion there. The SRAM's filler strips (2 x 0.82um)
    reach 0.005um past its own fill-blocking markers, and Magic 1.0.493 measures that
    lip alone. One SRAM with a single wire over it gives the same 112 reports; with
    the lip trimmed, 0. Our design has no device-layer shapes there. 1.0.471 ignores
    those markers, so our own run did not show them.

  ChipFoundry should confirm that they accept these for their SRAM.

## Layout of the accelerator alone (sky130)

`asic/nn_accel/`: OpenLane 2.3.10, target 10.5ns (met), clock gates included
(`NN_CLKGATE`). The pins are timed against assumptions about the rest of the
chip (`nn_accel.sdc`).

| | 1st layout | 2nd | 3rd | **4th (final)** |
|---|---|---|---|---|
| Guaranteed (slow corner) | 14.0ns, 71.6MHz | 11.9ns, 84.2MHz | 11.26ns, 88.8MHz | **10.12ns, 98.8MHz** |
| Typical | 8.8ns | 8.5ns | 8.1ns, 123MHz | **8.1ns, 124MHz** (between registers: 5.3ns) |
| Cells | 0.482mm² | 0.429mm² | 0.426mm² | **0.449mm²** |
| Block | 0.824mm² | 0.840mm² | 0.836mm² | **0.836mm²** |
| Routing / antenna violations | 0 / 0 | 0 / 0 | 0 / 0 | **0 / 0** |
| Pins over the 0.75ns slew limit, slow corner | | | 291 | **0** |
| DRC (Magic, KLayout), LVS | clean | not run | clean | **clean** |
| Hold between registers | met | missed by 0.07ns | met | **met at all corners** |

For comparison: `c9` guarantees 71.5MHz, the unpushed `c13` 86.3MHz. The
accelerator would not limit either.

The 4th layout has the same RTL as the 3rd. The difference is `LAYERS_RC` in
`run.sh`: OpenROAD by default assumes half the real wire load and stops
repairing too early (`docs/handoff_layout_flow.md`).

Open points:

- Hold at five output pins (`mem_addr_o`, `mem_wdata_o`) misses by up to 0.015ns
  in the fast corner. It depends on the assumed clock delay outside the block.
- In the whole-chip layout hold is met everywhere.

What the layouts led to:

- One signal (`c_dw`, depthwise or not) took 7ns through a chain of buffers.
  It and the requantizer's operands now have local copies (`nn_keep`).
- The memory word and the finished output byte are registered, and the check
  whether the next set may start is worked out a cycle early. Together 0.7% more
  cycles.
- Earlier, before layout: carry-save trees and Han-Carlson adders (`nn_add`,
  since Yosys and ABC turn a plain `+` into a ripple chain), and comparisons a
  cycle early.

These adders suit the ASIC. On an FPGA they would not use the carry chains, so
the LUT count is higher than the 2,200 estimated for the first version.

**Before layout**, core (`c9`), memories and the final accelerator together
(`asic/power/soc_sta.sh`, crude wire model that is several ns too fast): in the
slow corner the core's slowest path is 10.7ns, the accelerator's 7.9ns, so the
core sets the clock. Chip logic is 0.480mm² in this estimate; an earlier one had
0.190mm² without the accelerator and 0.457mm² with it.

## Clock gating

With `NN_CLKGATE` defined, the control logic's clock stops while there is
nothing to do, and each group of data registers is clocked only when it stores.
158 clock gates (`sky130_fd_sc_hd__dlclkp_2`). Without the define the registers
have enables and behave the same, for simulation and FPGA. When first added:
228µJ down to 172µJ per inference (whole chip), and 0.310mm² down to 0.273mm².

## Power

**The accelerator alone, from the final layout** (`asic/nn_accel/power.sh`:
extracted wires, typical corner, 1.8V, 25C):

| | At 100MHz | Per cycle |
|---|---|---|
| Running keyword spotting | 35.7mW | 357pJ (90µJ per inference) |
| Idle, the core running | 1.9mW | 19pJ |

Idle power is 83% clock tree. The 3rd layout took 33.7mW and 1.8mW.

**The whole user area, from its final layout** (`asic/power/chip_power.sh`,
extracted wires, typical corner): one inference, 251,702 cycles, outputs correct.

| | Before layout | 2nd layout | **3rd (final)** | Share |
|---|---|---|---|---|
| Logic gates | 32.4µJ | 97.4µJ | **97.9µJ** | 35% |
| Clock tree | 20.1µJ | 110.4µJ | **59.5µJ** | 21% |
| Flip-flops | 44.8µJ | 47.9µJ | **47.8µJ** | 17% |
| Program SRAM (the CPU polling, almost all of it) | 39.0µJ | 39.0µJ | **39.0µJ** | 14% |
| Data SRAM | 36.5µJ | 36.5µJ | **36.5µJ** | 13% |
| Idle SRAM | 1.6µJ | 1.6µJ | **1.6µJ** | 1% |
| **Total** | 174µJ | 333µJ | **282µJ** | |

That is 1,121pJ per cycle while computing: 80mW at 71.5MHz, 98mW at 87.7MHz, 140mW
at 125MHz; 108pJ per multiply-accumulate, 0.019 TOPS/W (one multiply-accumulate
counted as 2 operations).

- **The estimate before layout was 38% too low.** It had crude wires and no
  clock tree across the chip. Don't use 174µJ.
- **The 2nd layout's clock tree wasted 51µJ.** CTS was told to even out the clock
  levels across the clock gates, which took 2,312 extra buffers. Without them
  (`CTS_BALANCE=0`) speed and hold came out slightly better.

How: activity from 25 windows of 200 cycles spread over the inference, OpenSTA
for the cells, exact access counts times the vendor's energy per access for the
SRAMs. SRAM energy from the sampled windows agrees within 1%.

What could move it:

- Glitches are not simulated in either (zero-delay gates), so both read low.
- The SRAM file gives 77.6pJ for each clock edge. This follows the format's
  definition, two edges per access (155pJ). If the vendor meant 77.6pJ per
  access, the total is about 38µJ lower.
- Caravel's own circuits and the pads are not included.

To run: put the sky130 and CF_SRAM liberty files in `build/power/`, then before
layout `synth.sh`, `buffer.sh`, `sim.sh accel 100 50`, `power.sh accel` (`STA=`
path to OpenSTA), after it `chip_power.sh <run>`. Layout: `PDK_ROOT=... asic/nn_accel/run.sh --run-tag x`, then
`asic/nn_accel/power.sh asic/nn_accel/runs/x`.

**With the new core and sleep** (`j3`): one inference, 249,771 cycles, outputs correct.

| | `d3`, core polls | **`j3`, core sleeps** | Share |
|---|---|---|---|
| Logic gates | 97.9µJ | **51.3µJ** | 33% |
| Clock tree | 59.5µJ | **36.3µJ** | 24% |
| Flip-flops | 47.8µJ | **26.7µJ** | 17% |
| Program SRAM | 39.0µJ | **1.7µJ** | 1% |
| Data SRAM | 36.5µJ | **36.3µJ** | 24% |
| Idle SRAM | 1.6µJ | **1.7µJ** | 1% |
| **Total** | 282µJ | **154µJ** | |

617pJ per cycle: 55mW at 89.8MHz, 77mW at 125MHz; 59pJ per multiply-accumulate,
0.034 TOPS/W.

## Verification

- **Random operations against a reference model** (`sim/run_nn_accel.sh`):
  - about 3,700 random operations per seed, 4 seeds: shapes, strides, zero
    points, shifts 0–15, rounding ties;
  - a random "core" competes for the port, and its loads are checked;
  - all 64KB of memory are compared after every test, which also catches stray
    writes.
- **It found one bug,** fixed: single rounding with shift 0 did not round.
  Keyword spotting never uses that combination.
- **Planted bugs:** in the depthwise and requantize logic 8 of 8 found; after the
  timing changes 9 of 10. The tenth showed that some logic was not needed; it
  was removed. Clock gating 4 of 4, the changes after the layouts 6 of 6.
- **Adders and multipliers** against `+` and `*`: 200,000 cases each, 0 wrong.
- **Synthesized gates** (Yosys, generic, clock gates included) pass the same
  test: 274 operations. A whole keyword-spotting inference is also correct on
  the chip's sky130 gates and on the accelerator's netlist after layout.
- **Whole user design over Wishbone** (`run.sh soc`), unrelated clocks:
  load, run, read back. Includes stopping the chip in the middle of an
  inference and starting again.
- **The core is undisturbed:** with ACCEL=0, the documented run is unchanged.
  With ACCEL=1 and the accelerator unused, the CPU-only program takes the same
  38,012,550 cycles (both checked on the first version; the core side has not
  changed since). The six `tb_core_pipelined_*` tests pass.
- **The new core** (no Sail run of it; `c9` at `7ad5432` is Sail-verified, and the
  new core is compared with it):
  - 60 of 60 random programs give the same register writes and stores as `7ad5432`;
  - 60 of 60 random programs with `WFI` strewn in pass, and 24 of 24 with the clock gates;
  - riscv-arch-test: 47 of 52 (39 of 44 I, 8 of 8 M) on the chip's configuration; the
    5 failures are the word-crossing misaligned accesses left out by design;
  - CoreMark's CRCs are correct.
- **ChipFoundry's precheck:** the 15 required checks pass on `j3` (above).

**The 64-bit version** (RTL and synthesized gates, no layout):

- Random operations: 4 seeds, about 3,000 each, 0 wrong; 500 per seed with clock gates.
- After the area work: the same tests again, with the library cells too; the multipliers and
  adders alone (all 131,072 inputs of the 9x8 one); 6 more planted bugs, all found.
- Planted bugs in the first version: 13 of 14 found. The one missed removes a safeguard (`rows_free`) that no
  test has needed; kept. The unmodified design was tested separately, not in that run.
- 60 keyword-spotting inputs (720 outputs), and four inferences on the whole user design
  over Wishbone: 0 wrong. One inference on the chip's sky130 gates: correct.
- Core: the seven `tb_core_pipelined_*` tests pass; 100 of 100 random programs give the
  same writes, stores and cycles as `j3`'s core; `WFI` in 60 of 60 programs, 24 of 24 with
  clock gates; riscv-arch-test 47 of 52, the same 5 as before.

## Run

    sim/run_nn_accel.sh                      # the accelerator alone
    bench/kws_accel/run.sh accel 60          # keyword spotting, 60 inputs
    bench/kws_accel/run.sh cpu | cpu_tuned   # the CPU versions
    bench/kws_accel/run.sh soc               # the whole user design

## Next steps

- **Ask ChipFoundry** whether they accept Magic's reports inside their SRAM ("ChipFoundry's
  precheck" below `j3`).
- **Lower supply:** ask ChipFoundry about `vccd1` below 1.62V (above).
