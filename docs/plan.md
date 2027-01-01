# Plan for the remaining work (2027-01-01)

**The layout with everything in it is finished (`m9`, 4KB + 64KB)** and better than `r11` for the goal, so steps 1 and 2 are done. Every step is judged by
speed per area and energy per inference; a step that only trades area for speed is dropped. Each result goes into docs/metrics.md.

## 1. Before a layout: simulation only

| Step | Why | Done when |
|---|---|---|
| 1.1 Energy with 4KB + 64KB: **done** | | 173µJ per image, keyword spotting unchanged at 53.0µJ (docs/design-notes.md, 2026-12-31) |
| 1.2 Fewer pauses and repeated reads in narrow layers: **done, kept** | | Visual wake words 1.56x faster per area, 137µJ instead of 173µJ; keyword spotting unchanged (docs/nn_accel.md) |
| 1.3 The reduced network on NVDLA: **done** | | Ours has 7.6x its speed per mm² of logic, 5.0x with memory (docs/comparison.md) |
| 1.4 Faster loading on Caravel: **done** | | One image loads in 15.4ms from Caravel's flash, close to what its one data line allows; visual wake words passes on the whole Caravel chip (docs/design-notes.md, 2026-12-31) |
| 1.5 Accuracy on the official test sets: **done** | | Visual wake words 84.8%, keyword spotting 90.1%, both on the simulated design (docs/design-notes.md, 2027-01-01) |

**Decision A (owner): which memory goes into the next layout. Decided 2026-12-31: 4KB + 64KB.**

| | Area against `r11` | Runs |
|---|---|---|
| Keep `r11`, no new layout | 0 | keyword spotting |
| 4KB + 48KB | about -12% | keyword spotting only |
| 4KB + 64KB | about +4% | keyword spotting and visual wake words |

## 2. One layout with everything in it: done

All four steps passed. Against `r11`: keyword spotting 5.5% less energy, 6% faster at -40C and 1.60V, 2% more area, and visual wake words runs (docs/nn_accel.md).

1. New floorplan (13 or 17 SRAM blocks instead of 16), checked with the early timing estimate before the long run.
2. Layout, then timing at all corners, from -40C to 100C.
3. LVS, DRC, antennas, supply drop, simulation of the final gates, ChipFoundry's precheck.
4. Final energy, clock, area and cycles, relative to `r11`. If it isn't better for the chosen goal, `r11` stays the final layout.

## 3. Towards manufacturing

Nothing is sent to ChipFoundry without the owner's decision.

1. **Decision B (owner): submit or not, and on which shuttle.** Next with dates: CI2705, commit by 2027-03-20, tapeout 2027-05-19 (CLAUDE.md, "ChipFoundry").
   Known cost: $14,950 plus $2,500 for the SRAM.
2. Questions to ChipFoundry, once the owner agrees to ask: are the dates right; do they accept Magic's reports inside their own SRAM; what are its real
   input gate areas (our antenna check assumes them); may the supply go below 1.62V; does the SRAM's fee apply, as their marketplace lists it as free; can they ship here?
3. License: **done**, Apache-2.0.
4. Their checklist also asks for a whole-chip simulation with the final gates; so far the gates ran as the user design alone, and the whole chip as RTL.
   Then the project folder in their layout, a final precheck with their current version, and submission of the user area's GDS.
5. Before chips arrive: a bring-up plan and firmware for Caravel's evaluation board (load, self-test, both networks, clock sweep, power).

## Optional, only on request

- FPGA: run the finished build on an Arty A7-35T; needs the board.
- Image classification: needs 95KB or more, or 4-bit weights with retraining.
- Anomaly detection without reloading: needs about 280KB, or a faster way to load.

Not planned: BF16, softmax in hardware, attention, RadioML, and trap support for the 5 architecture tests that fail by design.
