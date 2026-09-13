# riscv-cpu

A RISC-V processor built from scratch on FPGA — a learning project aimed at
genuinely understanding processor architecture and hardware/software
co-design, not a toy exercise. It's built to reach a real, benchmarkable
state, then extended with a custom ML (GEMM) accelerator.

## Goal

Design, implement, and verify an RV32I core in SystemVerilog, bring it up on
real hardware, run real software on it, and benchmark it against known
reference cores. Then extend it with a general matrix-multiply (GEMM)
accelerator — the same building blocks used for both CNN and transformer
workloads.

**Core principle:** never let an AI coding assistant write something that
can't be explained back. Tools like Claude Code are used here to get
unstuck, generate starting points, explain concepts, write testbenches, and
review work — not to write the design unsupervised.

## Target hardware

[Arty A7-35T](https://digilent.com/reference/programmable-logic/arty-a7/start) (Xilinx/AMD Artix-7, 20,800 LUTs)

## Toolchain

Industry-standard tooling, chosen deliberately over easier alternatives:

| Purpose | Tool |
|---|---|
| HDL | SystemVerilog |
| Synthesis / implementation | AMD Vivado WebPACK (native Windows) |
| Simulation | Verilator and/or ModelSim/Questa Starter (WSL2) |
| Waveform viewing | GTKWave / Vivado built-in |
| RISC-V toolchain | riscv-gnu-toolchain (GCC), GDB, OpenOCD, Spike (WSL2) |
| Compiler extension target | LLVM (TableGen backend) |
| Version control | Git |

## Dev environment

- Windows host + WSL2 Ubuntu 24.04.4 LTS
- Vivado runs natively on Windows; everything else runs in WSL2
- Project lives on the WSL2 native filesystem (not `/mnt/c`) for I/O
  performance
- JTAG/USB flashing via `usbipd-win` passthrough or Vivado Hardware Manager
  on Windows

## Development stages

1. **SystemVerilog fundamentals** — ALU, register file, FSMs (Nandland
   YouTube series)
2. **RV32I core** — fetch, decode, execute, writeback. Reference cores:
   PicoRV32, SERV, VexRiscv. Primary text: Harris & Harris, *Digital Design
   and Computer Architecture: RISC-V Edition* (EdX ENGR85A/85B)
3. **Software bring-up** — bare-metal C, UART, memory-mapped I/O
4. **GEMM/ML accelerator extension** (see below)

### Correctness gate

Required to pass before any performance-tuning work begins:

- [ ] `riscv-tests` — PASS
- [ ] `riscv-arch-test` — PASS

## Benchmark targets

Primary metric: **CoreMark/MHz**. IPC, Fmax, LUT/FF/BRAM usage, and power are
tracked in [`docs/metrics.md`](docs/metrics.md) after every milestone.

| Core | CoreMark/MHz | Notes |
|---|---|---|
| SERV | ~0.14 | bit-serial, smallest RISC-V core |
| PicoRV32 | ~0.9 | clean reference, no pipeline |
| VexRiscv (small / full) | ~1.4 / ~3.9 | SpinalHDL, configurable, Linux-capable |
| SiFive E31 (silicon) | ~3.5 | commercial embedded core |
| Apple M4 (1 P-core) | ~2.7 | ceiling reference, OoO, 3nm |

Realistic near-term target: **1.0–1.5 CoreMark/MHz** with a basic 5-stage
pipeline.

## ML accelerator extension

Reframed as a general GEMM (matrix multiply) accelerator — the same hardware
serves both CNN and transformer linear layers. Built additively, stage by
stage:

1. Single MAC unit → `CUSTOM.MAC`
2. 4-wide SIMD MAC → `CUSTOM.SIMD_MAC`
3. Systolic array (target 4×4 = 16 MACs/cycle)
4. Scratchpad BRAM + DMA engine (addresses the memory-wall problem)
5. INT8 datapath, including a REQUANTISE unit (INT32 acc → INT8, fixed-point
   scale, per Jacob et al. 2018)
6. BF16 datapath added *additively* (separate array, FP32 accumulation,
   BF16 converter) — does not modify the INT8 hardware
7. LUT-approximated softmax unit, if extended to full transformer attention
8. Stretch goal: FlashAttention-style tiled attention

Custom instructions live in the `custom-0`..`custom-3` opcode spaces:
`CUSTOM.GEMM.INT8`, `CUSTOM.GEMM.BF16`, `CUSTOM.REQUANT`,
`CUSTOM.CVT.FP32toBF16`.

Estimated LUT budget on the Arty A7-35T: ~11,500 / 20,800 (~55%) for the core
plus both INT8 and BF16 arrays.

Benchmark reference: Google TPU v1 (256×256 INT8 systolic array, 28nm,
700MHz, 92 TOPS, ~2.3 TOPS/W) — not a RISC-V core, but datatype-matched and
fully documented in the 2017 ISCA paper. MLPerf-style workloads (ResNet-50,
BERT layers) are used for comparison. TOPS/W, MXU utilization %, and
roofline position are tracked in `docs/metrics.md`.

## Repository layout

```
.
├── CLAUDE.md          # full project charter and design reasoning
├── docs/
│   └── metrics.md      # benchmark dashboard, updated per milestone
└── README.md
```

## Status

Early stage — see [`CLAUDE.md`](CLAUDE.md) for the up-to-date checklist. Git
history and this README are the current state of the project; no
SystemVerilog has been written yet.

## License

Personal learning project — no license file yet.
