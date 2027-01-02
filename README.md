# riscv-cpu

## Introduction

A RISC-V processor with a neural-network accelerator, written from scratch in
SystemVerilog and laid out as a chip. The target is ChipFoundry's Caravel
platform on the SkyWater 130nm process (sky130). An FPGA build of the same
design is the second target.

The goal is a small chip that runs a real ML workload well for its area and
energy: keyword spotting and visual wake words from the MLPerf Tiny benchmark.

- **Core:** pipelined RV32IM with branch prediction. It sleeps while the
  accelerator works.
- **Accelerator:** 64 INT8 multipliers on the core's data memory. It runs the
  whole network from one start command, with results identical to TensorFlow Lite's.
- **Memory:** 4KB program and 64KB data, in ChipFoundry's SRAM blocks.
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

**Keyword spotting** (which of 10 words is spoken):

| | |
|---|---|
| Accuracy | **90.1%** on MLPerf Tiny's 1,000 test clips (its minimum: 90%) |
| Cycles per inference | **53,880** (mean of all 4,890 clips in the test set) |
| Multipliers at work | **76%** |
| Energy per inference | **89.7µJ** (typical, 1.80V, 25C; mean of 8 random test clips, 88.4 to 90.8) |
| Clock speed, typical | 125MHz (1.80V, 25C), 0.43ms per inference |
| Clock speed, slowest corner | 76MHz (1.60V, -40C), 0.71ms per inference |
| Idle power, clock stopped | 0.53mW (typical, 100MHz supplied) |
| Area | 1.14mm² logic + 2.02mm² SRAM |

**Visual wake words** (is a person in the picture): **84.8%** accuracy on MLPerf Tiny's 1,000 test
pictures (its minimum: 80%), shrunk to 96x96 by us. 162,800 cycles and 221µJ per picture, 1.30ms at 125MHz (typical, 1.80V, 25C).

Accuracy is from simulating the design on every test input; all outputs equal TensorFlow Lite's.
Clock, energy, power and area are of the finished layout with its extracted wires. The
125MHz is the SRAM's own limit.

**Core:** 2.44 CoreMark/MHz (RV32IM, -O2). For comparison, VexRiscv publishes
2.30 to 2.57 for its full RV32IM versions. Compilers and settings may differ.

**FPGA:** 72MHz after routing, or 0.75ms per inference, using 84 of 90 DSP blocks.

All results: [`docs/metrics.md`](docs/metrics.md).

## Repository

| Folder | Contents |
|---|---|
| `rtl/` | The design |
| `sim/`, `bench/` | Tests and benchmarks |
| `asic/`, `fpga/` | Chip layout and FPGA builds |
| `sw/` | Software that runs on the core |
| `docs/` | [Accelerator](docs/nn_accel.md), [chip design](docs/caravel_soc.md), [decision log](docs/design-notes.md) |

## License

[Apache-2.0](LICENSE). Parts from other projects keep their own terms:
[`THIRD_PARTY.md`](THIRD_PARTY.md). ChipFoundry's SRAM files are proprietary and not included.
