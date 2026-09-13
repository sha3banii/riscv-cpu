# RISC-V Learning Project

## Goal
Build a RISC-V processor from scratch on FPGA to deeply learn processor
architecture and hardware/software co-design — not a toy exercise, but a
project that reaches a genuinely useful, benchmarkable state, extended with
a custom ML (GEMM) accelerator. See docs/design-notes.md for full reasoning
behind every decision below.

## Core Principle
Never let Claude Code write something I can't explain back. Use it to get
unstuck, generate starting points, explain concepts, write testbenches, and
review my work — not to write the whole design unsupervised.

## Target Hardware
Arty A7-35T (Xilinx/AMD, 20,800 LUTs)

## Toolchain (industry standard, chosen deliberately over easier alternatives)
- HDL: SystemVerilog (not Verilog, not HLS, not Amaranth/Chisel)
- Synthesis/Implementation: AMD Vivado WebPACK — runs natively on Windows
- Simulation: Verilator (WSL2) and/or ModelSim/Questa Starter
- Waveform viewing: GTKWave or Vivado built-in
- RISC-V toolchain: riscv-gnu-toolchain (GCC), GDB, OpenOCD, Spike — all in WSL2
- Compiler extension target: LLVM (TableGen backend, not writing a compiler from scratch)
- Version control: Git

## Dev Environment
- Windows host + WSL2 Ubuntu 24.04.4 LTS (Noble Numbat)
- Vivado: native Windows
- Everything else: WSL2
- Project lives at ~/projects/riscv-cpu (WSL2 native filesystem — NOT /mnt/c,
  for filesystem performance)
- JTAG/USB flashing: via usbipd-win passthrough, or Vivado Hardware Manager
  run natively on Windows

## Development Stages
1. SystemVerilog fundamentals (ALU, register file, FSMs) — Nandland YouTube
2. RV32I core: fetch, decode, execute, writeback — reference cores: PicoRV32,
   SERV, VexRiscv. Textbook/course: Harris & Harris "Digital Design and
   Computer Architecture: RISC-V Edition" via EdX ENGR85A/85B
3. Software bring-up: bare-metal C, UART, memory-mapped I/O
4. GEMM/ML accelerator extension (see below)

## Correctness Gate (required before any performance work)
- riscv-tests: PASS
- riscv-arch-test: PASS

## Benchmark Targets & Reference Ladder
Primary metric: CoreMark/MHz. Track IPC, Fmax, LUT/FF/BRAM usage, power in
docs/metrics.md after every milestone.

| Core                  | CoreMark/MHz | Notes                              |
|-----------------------|--------------|-------------------------------------|
| SERV                  | ~0.14        | bit-serial, smallest RISC-V core   |
| PicoRV32              | ~0.9         | clean reference, no pipeline        |
| VexRiscv (small/full) | ~1.4 / ~3.9  | SpinalHDL, configurable, Linux-cap. |
| SiFive E31 (silicon)  | ~3.5         | commercial embedded core            |
| Apple M4 (1 P-core)   | ~2.7         | ceiling reference, OoO, 3nm         |

Realistic near-term target: 1.0-1.5 CoreMark/MHz with a basic 5-stage pipeline.

## ML Accelerator Extension (staged, additive)
Reframed as a general GEMM (matrix multiply) accelerator — same hardware
serves CNN and transformer linear layers.

Build order:
1. Single MAC unit -> CUSTOM.MAC instruction
2. 4-wide SIMD MAC -> CUSTOM.SIMD_MAC
3. Systolic array (target 4x4 = 16 MACs/cycle)
4. Memory: scratchpad BRAM + DMA engine (solves the memory-wall problem)
5. INT8 datapath first, including REQUANTISE unit (INT32 acc -> INT8, fixed-
   point scale per Jacob et al. 2018 "integer-arithmetic-only inference")
6. BF16 datapath added ADDITIVELY (separate array, FP32 accumulation, BF16
   converter) — does not modify the INT8 hardware
7. Softmax unit (LUT-approximated) if extending to full transformer attention
8. Stretch: FlashAttention-style tiled attention (research-level)

Custom instructions (opcode spaces custom-0..custom-3):
CUSTOM.GEMM.INT8, CUSTOM.GEMM.BF16, CUSTOM.REQUANT, CUSTOM.CVT.FP32toBF16

Estimated LUT budget on Arty A7-35T: ~11,500/20,800 (~55%) for core + both
INT8 and BF16 arrays.

Benchmark target: Google TPU v1 (256x256 INT8 systolic array, 28nm, 700MHz,
92 TOPS, ~2.3 TOPS/W) — NOT RISC-V, it's a CISC coprocessor driven by a host
CPU, but datatype-matched and fully documented in the 2017 ISCA paper.
Use MLPerf-style workloads (ResNet-50, BERT layers) for comparison.
Track TOPS/W, MXU utilisation %, roofline position in docs/metrics.md.

## Current Status
- [x] WSL2 + Ubuntu 24.04.4 LTS installed and confirmed
- [x] Project directory created at ~/projects/riscv-cpu
- [x] Build dependencies installed (build-essential, autoconf, gawk, bison,
      flex, texinfo, libgmp/mpfr/mpc-dev, etc.)
- [ ] Git initialized
- [ ] Claude Code installed
- [ ] riscv-gnu-toolchain built
- [ ] Vivado installed (Windows)
- [ ] First SystemVerilog module (AND gate / ALU) written and simulated

## Reference Docs In This Repo
- docs/design-notes.md — full conversation history and reasoning
- docs/metrics.md — benchmark dashboard, updated per milestone
