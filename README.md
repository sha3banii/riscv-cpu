# riscv-cpu

## Introduction

A RISC-V processor with a neural-network accelerator, written from scratch in
SystemVerilog and laid out as a chip. The target is ChipFoundry's Caravel
platform on the SkyWater 130nm process (sky130). An FPGA build of the same
design is the second target.

The goal is a small chip that runs a real ML workload well for its area and
energy: keyword spotting from the MLPerf Tiny benchmark.

- **Core:** pipelined RV32IM with branch prediction. It sleeps while the
  accelerator works.
- **Accelerator:** 64 INT8 multipliers on the core's data memory. It runs the
  whole network from one start command, with results identical to TensorFlow Lite's.
- **Memory:** 16KB program and 48KB data, in ChipFoundry's SRAM blocks.
- **System:** loaded, started and read over Caravel's Wishbone bus. The clock
  to the core, accelerator and memory stops when idle.

![Floorplan of the finished chip layout with its main parts labeled, and a diagram of how they connect](docs/floorplan.png)

*Block and cell positions are real; the borders between functions are approximate.*

**Status:** the design, its verification and the full chip layout are complete.
Nothing has been submitted for manufacturing.

Claude (Anthropic's AI model) does the design, verification and layout. The
project owner sets the goals and decides on scope.

## Flows

**Verification.** Simulation uses Verilator and Icarus Verilog:

- **Core:** riscv-arch-test, and random programs checked against a reference
  core that was verified with the official RISC-V Sail model.
- **Accelerator:** random operations compared with a reference model.
- **System:** keyword spotting on the synthesized chip gates and in a simulation
  of the whole Caravel chip.

riscv-arch-test passes 47 of 52. The other 5 are misaligned accesses that cross
a word boundary, which the core leaves out by design.

**ASIC (primary).** RTL to finished layout with open-source tools:

| Step | Tools |
|---|---|
| Synthesis, placement, routing | OpenLane 2 (Yosys, OpenROAD) with our own added steps |
| Timing and power | OpenSTA on extracted wires, from -40C to 100C |
| Layout checks | KLayout, Magic, Netgen, our own fast layout-against-netlist check |
| Submission check | ChipFoundry's precheck |

**FPGA (secondary).** Arty A7-35T, with Yosys and nextpnr (openXC7). It
simulates cycle for cycle like the chip, and has not been run on a board.

More detail: [layout flow](docs/handoff_layout_flow.md),
[FPGA build](fpga/README.md).

## Benchmarks

**Keyword spotting** (60 test inputs, all outputs correct):

| | |
|---|---|
| Cycles per inference | **53,153** |
| Multipliers at work | **77%** |
| Energy per inference | **99.2µJ** (typical, 1.80V, 25C) |
| Clock speed, typical | 125MHz (1.80V, 25C), 0.43ms per inference |
| Clock speed, slowest corner | 72MHz (1.60V, -40C), 0.74ms per inference |
| Idle power, clock stopped | 0.55mW (typical, 100MHz supplied) |
| Area | 1.19mm² logic + 1.90mm² SRAM |

Clock, energy, power and area are of the finished layout with its extracted wires. The
125MHz is the SRAM's own limit.

**Core:** 2.44 CoreMark/MHz (RV32IM, -O2). For comparison, VexRiscv publishes
2.30 to 2.57 for its full RV32IM versions. Compilers and settings may differ.

**FPGA:** 72MHz after routing, or 0.74ms per inference, using 84 of 90 DSP blocks.

All results: [`docs/metrics.md`](docs/metrics.md).

## Repository

| Folder | Contents |
|---|---|
| `rtl/` | The design |
| `sim/`, `bench/` | Tests and benchmarks |
| `asic/`, `fpga/` | Chip layout and FPGA builds |
| `sw/` | Software that runs on the core |
| `docs/` | [Accelerator](docs/nn_accel.md), [chip design](docs/caravel_soc.md), [decision log](docs/design-notes.md) |

ChipFoundry's SRAM files are proprietary and not included. No license has been
chosen yet.
