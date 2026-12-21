# RISC-V Learning Project

## Goal
Build a RISC-V processor from scratch on FPGA to deeply learn processor
architecture and hardware/software co-design — not a toy exercise, but a
project that reaches a genuinely useful, benchmarkable state, extended with
a custom ML (GEMM) accelerator. See docs/design-notes.md for full reasoning
behind every decision below.

## Working Model
Claude drives the work as the expert (decided 2026-12-20, replacing the
earlier "never write something I can't explain back" rule): design,
implementation, verification and physical design end to end, with every
result verified and documented (docs/design-notes.md, docs/metrics.md).
Decisions that change scope or direction still go to me first.

## Target Hardware
Arty A7-35T (Xilinx/AMD, 20,800 LUTs)

## Toolchain (industry standard, chosen deliberately over easier alternatives)
- HDL: SystemVerilog (not Verilog, not HLS, not Amaranth/Chisel)
- Synthesis/Implementation: open-source Yosys + nextpnr-xilinx (F4PGA) is
  the primary low-friction path (free, runs in WSL2, no Windows install
  required) — chosen 2026-10-03 to remove friction while Vivado isn't set
  up yet. AMD Vivado WebPACK (native Windows, free for the Arty A7's
  XC7A35T) remains the reference/sign-off tool for the numbers that go in
  docs/metrics.md, since its timing analysis and resource mapping for
  Xilinx 7-series parts are more mature than Yosys/nextpnr's.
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
- riscv-arch-test: 39/44 PASS, not 44/44 — by deliberate design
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
Comparison is on normalized metrics (TOPS/W, MXU utilisation %, roofline
position), not raw throughput — TPU v1 (28nm, datacenter-scale array) vs.
our design (SKY130 130nm or FPGA, 4x4 array) differ by orders of
magnitude in absolute terms for reasons that have nothing to do with
architectural quality. State the SKY130-vs-28nm node gap explicitly
whenever comparing.

Workload: MLCommons MLPerf Tiny (github.com/mlcommons/tiny) — the actual
industry-standard benchmark suite for this hardware class, with real
published multi-chip results (decided 2026-10-04, see
docs/design-notes.md):
  1. Anomaly Detection (AD) first — pure fully-connected autoencoder (four
     128-unit FC layers, 8-unit bottleneck, ToyADMOS dataset), i.e. a pure
     stack of matrix-vector multiplies. Simplest possible GEMM-accelerator
     workload; no convolution/addressing complexity to get right first.
  2. Keyword Spotting (KWS) second, once convolution works — DS-CNN,
     38.6K params, 2D depthwise-separable conv over an MFCC spectrogram
     (Speech Commands v2). NOT a 1D conv over raw samples, despite the
     original "1D CNN" framing — still GEMM-mappable the same way TPU v1
     itself executes CNNs (via matrix multiply, not literal conv hardware).
Real comparison points exist today in MLPerf Tiny v1.4's results sheet,
including an FPGA entry (Andes AX27 on a Kintex-7 board): KWS 4.09ms,
AD 0.84ms — direct precedent for an FPGA submission in this exact
leaderboard. Track TOPS/W, MXU utilisation %, roofline position, and
these two tasks' latency in docs/metrics.md.

Still open (2026-10-04): RadioML (DeepSig, raw I/Q modulation
classification) as a secondary/demo-only workload — genuinely matches
the original "1D CNN" framing and has real FPGA accelerator papers
(FINN, RFSoC) to point to, but no standardized cross-chip leaderboard
like MLPerf Tiny has. FPGA board choice is deferred until resource
estimates from the real accelerator design are in (Arty A7-35T is
discontinued; A7-100T confirmed available new for $314 — see
docs/design-notes.md). Energy (TOPS/W-equivalent) numbers from the
MLPerf Tiny results sheet not yet pulled.

## ASIC Exploration (potential, added 2026-10-03; path scoped 2026-10-15)
Scope isn't fixed — this is a potential exploration track, not a
committed deliverable. This is a genuinely different discipline from
FPGA bring-up (floorplanning, clock tree synthesis, power distribution,
DRC/LVS sign-off) and a separate skill track, not a natural extension
of the FPGA work.

Real progress so far: the open-source OpenLane/OpenROAD RTL-to-GDSII
flow (SkyWater sky130) has already been run end to end on dmem_sram
(the real-SRAM-macro-backed memory block) — synthesis through GDS
stream-out and signoff, with timing closing cleanly. See
docs/design-notes.md's 2026-10-13/14/15 entries for the full story,
including two real tool-integration bugs found and fixed, and a real
remaining item (2 antenna violations, understood but not yet resolved).

**Shuttle choice is no longer hypothetical**: Tiny Tapeout's tiles
(~0.016mm²) are far too small for anything built so far — not viable.
**chipIgnite is the real target**, now run by **ChipFoundry**
(chipfoundry.io; founded by ex-Efabless staff after Efabless shut down in
early 2025, and it bought Efabless's IP). Checked 2026-11-21 on
ChipFoundry's own pages: **$14,950/project** (was $9,750 under Efabless)
for 100 QFN parts plus one Caravel eval board; sky130; **~10mm²** user
area on Caravel (also Caravel Mini ~2mm², OpenFrame ~15mm²); submission
is the user-area GDS only, checked with mpw_precheck. Payment: a $500
reservation, 50% at the commit deadline (60 days before submission),
the rest 14 days before. Listed shuttle: CI2612 (Dec 2026, deadlines
not published; "three shuttles in 2026" otherwise TBD). Unconfirmed on
their pages: user-area dimensions, and whether timing signoff is
checked. Alternatives: Cadence's SKY130 MPW service (aimed at academia;
latest round found closed Jan 2026) and wafer.space (GF180MCU, ~$7–8k
per ~20mm² slot — a different process, so the sky130 work and SRAM
macro wouldn't carry over). The chipIgnite target is built on the
pre-designed **Caravel** harness chip
(which already provides the IO pad ring, ESD, power distribution,
management core, and clocking — we don't design any of that). Our job
would be a `user_project_wrapper` module wrapping our own design to
Caravel's fixed port template, plus our own floorplan/PDN/P&R for just
that user area (2.920×3.520mm in the Caravel user-project template,
≈10.3mm²; confirm against ChipFoundry's current template before
committing) — the same skill already proven on
dmem_sram, just scoped to a bigger slice. Full detail, including what
comes back (packaged QFN64 chips + eval boards), the real bring-up
sequence, and PCB responsibility, is in docs/design-notes.md's
2026-10-15 entry.

Scale mismatch still applies to the full vision: the full pipelined
core + GEMM accelerator would not comfortably fit a single shuttle
submission's 10mm² budget. Corrected 2026-10-18 (an earlier version of
this entry pre-scoped the ASIC submission down to a single-cycle core
with no pipeline — that was premature and is not the actual plan):
the ASIC track targets whichever core design wins on performance
(pipelined included, same core the FPGA path is built on), not a
pre-emptively reduced one. Area is a constraint to check once the real
design is finalized, not a reason to de-scope before we're ready to
make that call. If it turns out to exceed 10mm², that gets dealt with
at that point (trim the design, split across submissions, or
reconsider), not decided in advance.
Final decision on whether/when to actually submit is still open.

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
