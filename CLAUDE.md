# RISC-V Processor with an ML Accelerator

## Goal
Build a RISC-V processor with a neural-network accelerator from scratch and
lay it out as a chip (ChipFoundry's Caravel, sky130). The aim is good speed
for its area and energy on a real ML workload (MLPerf Tiny keyword
spotting), not raw speed bought with area. See docs/design-notes.md for the
reasoning behind the decisions below.

## Working Model
Claude drives the work as the expert (decided 2026-12-20, replacing the
earlier "never write something I can't explain back" rule): design,
implementation, verification and physical design end to end, with every
result verified and documented (docs/design-notes.md, docs/metrics.md).
Decisions that change scope or direction still go to me first.

## Target Hardware
- **Primary: ASIC.** Caravel's user area on sky130, through ChipFoundry
  (chipIgnite). Top level: rtl/user_project_wrapper.sv.
- **Secondary: FPGA.** Arty A7-35T (Xilinx/AMD, 20,800 LUTs), the same
  design cycle for cycle (rtl/fpga_top_kws.sv, fpga/README.md).

## Toolchain
- HDL: SystemVerilog (not Verilog, not HLS, not Amaranth/Chisel)
- ASIC: OpenLane 2 (Yosys, OpenROAD) with our own steps in asic/flow;
  OpenSTA for timing and power; KLayout, Magic, Netgen and
  asic/flow/fast_lvs.py for checks; ChipFoundry's precheck, run locally.
  Recipe: docs/handoff_layout_flow.md
- FPGA: Yosys + nextpnr (openXC7). Vivado WebPACK (native Windows) is the
  reference for timing where it is available
- Simulation: Verilator and Icarus Verilog; GTKWave for waveforms
- Software: riscv-gnu-toolchain (GCC); the RISC-V Sail model as the
  architectural reference
- ChipFoundry's SRAM files (CF_SRAM_1024x32) are proprietary: never commit
  them, this repository is public

## Dev Environment
- Windows host + WSL2 Ubuntu 24.04.4 LTS (Noble Numbat)
- Vivado: native Windows
- Everything else: WSL2
- Project lives at ~/projects/riscv-cpu (WSL2 native filesystem — NOT /mnt/c,
  for filesystem performance)
- JTAG/USB flashing: via usbipd-win passthrough, or Vivado Hardware Manager
  run natively on Windows

## Correctness Gate (required before any performance work)
- **riscv-tests: formally retired from the gate (decided 2026-10-22,
  see docs/design-notes.md).** It needs Zicsr/privilege/trap support
  this core deliberately doesn't implement (confirmed by reading
  riscv-tests' own env/p/riscv_test.h; its shared macros require CSRs
  outright) — implementing a privilege/CSR/trap subsystem just to
  satisfy this suite's own test harness, with no other driver for that
  work, isn't a good use of scope right now. riscv-arch-test is the
  sole correctness standard going forward. If Zicsr/trap support is
  ever added for a real architectural reason (an actual exception
  handler, a real peripheral needing interrupts), riscv-tests becomes
  free to pass as a side effect, not a goal pursued for its own sake.
- riscv-arch-test, M extension: 8/8 PASS (47/52 with the base set below).
- riscv-arch-test, base set: 39/44 PASS, not 44/44 — by deliberate design
  decision (2026-10-18, see docs/design-notes.md), not a bug. The 5
  failures (Misalign-{lh,lhu,lw,sh,sw}-00) are exactly the cases where
  a misaligned access crosses a 4-byte word boundary; dmem.sv no
  longer supports that in hardware so it can map to real Block RAM
  (RISC-V's own spec permits this — Load/Store Address Misaligned
  exceptions exist precisely so an implementation can trap instead,
  same choice PicoRV32/SERV make). This core has no trap infrastructure
  yet, so the crossing case is simply not performed rather than
  trapped. Within-a-word misalignment is still fully supported. **39/44
  is the actual, current bar for this gate** — not 44/44, and not a
  number expected to change without a scope decision (e.g. implementing
  the multi-cycle crossing-case split discussed and deferred on
  2026-10-18).

## Benchmarks
Main metrics: keyword-spotting cycles, time and energy per inference, and
speed per area. For the core: CoreMark/MHz. Record clock speed, area and
power in docs/metrics.md after every milestone. Always give a clock speed
with its corner (voltage and temperature).

Core today: 2.45 CoreMark/MHz (RV32IM, -O2). References:

| Core | CoreMark/MHz | Source |
|---|---|---|
| VexRiscv full, no cache / max perf (RV32IM) | 2.30 / 2.57 | its README |
| VexRiscv small / max perf, no cache | 0.629 / 0.983 | measured here, RV32I program |
| PicoRV32 default / barrel shifter | 0.316 / 0.366 | measured here, RV32I program |

The measured rows ran the same RV32I program, on which our core had 0.943 at
the time (docs/metrics.md, 2026-11-07); don't compare them with 2.45.

## ML Accelerator
Built: rtl/nn_accel.sv, 64 INT8 multipliers and 4 TFLite-exact requantizers
on the core's data memory. A store to a memory address starts it, and it
reads its own list of operations; there are no custom instructions. Matrix
multiply (pointwise, fully connected, first convolution) and depthwise
convolution. Limits and design: docs/nn_accel.md.

Workload: MLCommons MLPerf Tiny (decided 2026-10-04, docs/design-notes.md):
  1. Keyword Spotting (DS-CNN): runs bit-exact, 53,134 cycles per inference.
  2. Anomaly Detection (fully connected autoencoder): not done yet.

Not planned unless decided: BF16, softmax in hardware, attention,
RadioML as a demo.

## ASIC
The whole user design is laid out in Caravel's user area (2.92 x 3.52mm):
asic/caravel_wrapper, docs/caravel_soc.md. Checks to pass before calling a
layout final: timing at all corners, LVS, DRC, antennas, supply drop, gate
simulation, and ChipFoundry's precheck.

ChipFoundry (chipfoundry.io), checked 2026-11-21 on its own pages:
- $14,950 per project for 100 QFN parts and one Caravel evaluation board;
  the CF_SRAM macro adds a flat $2,500 per project at tapeout.
- $500 reservation, 50% at the commit deadline (60 days before submission),
  the rest 14 days before.
- Listed shuttle: CI2612 (Dec 2026, deadlines not published then).
- Only the user area's GDS is submitted, checked with the precheck.

Alternatives looked at: Cadence's SKY130 MPW service and wafer.space
(GF180MCU, a different process). Details, packaging and bring-up:
docs/design-notes.md, 2026-10-15.

**Whether and when to submit is still open and is my decision.** Nothing is
submitted or sent to ChipFoundry without asking me.

## Current Status
- [x] RV32IM core, Sail-verified base, branch prediction, sleep (WFI)
- [x] Wishbone system for Caravel, simulated in the whole Caravel chip
- [x] Accelerator; keyword spotting bit-exact in simulation and on gates
- [x] Clock switch that stops the clock when idle
- [x] FPGA build of the accelerator design (not run on a board)
- [ ] Full chip layout of the current design (in progress)
- [ ] Anomaly detection network
- [ ] Decision on submitting to ChipFoundry

## Reference Docs In This Repo
- docs/design-notes.md — decision log and reasoning
- docs/metrics.md — benchmark results, updated per milestone
- docs/nn_accel.md — the accelerator: design, layout, power, verification
- docs/caravel_soc.md — the chip's user design
- docs/handoff_layout_flow.md — layout flow and recipe
- fpga/README.md — FPGA build
