# Plan for the remaining work (2026-12-31)

A finished layout exists (`r11`): keyword spotting, 16KB + 48KB. Everything below is about the RTL after it. Every step is judged by
speed per area and energy per inference; a step that only trades area for speed is dropped. Each result goes into docs/metrics.md.

## 1. Before a layout: simulation only

| Step | Why | Done when |
|---|---|---|
| 1.1 Energy with 4KB + 64KB | The missing relative figure: visual wake words per image, and keyword spotting against today's memory | µJ per inference for both, before layout, typical, 1.80V, 25C |
| 1.2 Fewer pauses in narrow layers | Visual wake words uses 24% of the multipliers; its 8-to-16-channel layer takes 719 cycles for 96 cycles' worth of multiplications | Kept only if speed per area rises on visual wake words and keyword spotting loses nothing; otherwise written down and dropped |
| 1.3 The reduced network on NVDLA | The comparison uses the full network on both | Speed per mm² for the same network, with memory |
| 1.4 Faster loading on Caravel | The image takes 15 to 26ms, computing 2ms. Firmware only: flash clock from 1.07 to 1.88MB/s | Visual wake words passes in the simulation of the whole Caravel chip |
| 1.5 Accuracy on the official images | Only equality with TensorFlow Lite is shown, on other photos | Needs the test set, which can't be reached from here |

**Decision A (owner): which memory goes into the next layout, if there is one.**

| | Area against `r11` | Runs |
|---|---|---|
| Keep `r11`, no new layout | 0 | keyword spotting |
| 4KB + 48KB | about -12% | keyword spotting only |
| 4KB + 64KB | about +4% | keyword spotting and visual wake words |

## 2. One layout with everything in it

Only after decision A, with the RTL frozen: partial sums, the gap setting, the chosen memory and whatever 1.2 keeps, in a single run.

1. New floorplan (13 or 17 SRAM blocks instead of 16), checked with the early timing estimate before the long run.
2. Layout, then timing at all corners, from -40C to 100C.
3. LVS, DRC, antennas, supply drop, simulation of the final gates, ChipFoundry's precheck.
4. Final energy, clock, area and cycles, relative to `r11`. If it isn't better for the chosen goal, `r11` stays the final layout.

## 3. Towards manufacturing

Nothing is sent to ChipFoundry without the owner's decision.

1. **Decision B (owner): submit or not, and on which shuttle.** The one noted here (CI2612) was for December 2026, so the next dates have to be looked
   up. Known cost: $14,950 plus $2,500 for the SRAM.
2. Two questions to ChipFoundry, once the owner agrees to ask: do they accept Magic's reports inside their own SRAM, and may the supply go below 1.62V?
3. The owner chooses a license for the public repository.
4. Final precheck with their current version, then submission of the user area's GDS.
5. Before chips arrive: a bring-up plan and firmware for Caravel's evaluation board (load, self-test, both networks, clock sweep, power).

## Optional, only on request

- FPGA: run the finished build on an Arty A7-35T; needs the board.
- Image classification: needs 95KB or more, or 4-bit weights with retraining.
- Anomaly detection without reloading: needs about 280KB, or a faster way to load.
- Deleting the old files from before the chip design.

Not planned: BF16, softmax in hardware, attention, RadioML, and trap support for the 5 architecture tests that fail by design.
