# GEMM accelerator — scoping (2026-11-21)

Scope for CLAUDE.md's ML accelerator track (MAC instruction → SIMD MAC →
4×4 systolic array → scratchpad + DMA → INT8 + requantize → BF16), against
the core as it now stands: RV32I, no M extension, no CSRs or traps,
CoreMark/MHz 0.919 (ASIC) / 0.943 (FPGA), ≈178MHz typical / ≈69.6MHz
guaranteed on sky130 and 180MHz on the Arty A7-35T. Numbers marked
*estimate* are mine and need checking against the reference models or
synthesis.

## 1. The workloads decide most of this

| | MLPerf Tiny AD | MLPerf Tiny KWS |
|---|---|---|
| Model | FC autoencoder: 640 → 4×128 → 8 → 4×128 → 640, ReLU | DS-CNN (depthwise-separable conv) on a 49×10 MFCC spectrogram |
| Parameters | ≈266K (≈270KB at INT8, per MLPerf Tiny) | ≈38.6K (≈39KB at INT8) |
| MACs / inference | ≈264K (*estimate*, from the layer sizes) | ≈2.7M (*estimate*; check against the reference) |
| Shape | GEMV, batch 1: **every weight used once** | convolutions: each weight reused across all output positions |
| Bytes per MAC (weights) | ≈1 | ≈0.015 |
| Bound by | **memory bandwidth** | compute |

Published comparison point (MLPerf Tiny v1.4, from CLAUDE.md): Andes AX27 on a
Kintex-7, AD 0.84ms, KWS 4.09ms.

**Consequence 1: AD is a bandwidth problem, not a compute problem.**
A 4×4 array does 16 MACs/cycle, but at batch 1 each of those needs a fresh
weight byte, so it needs 16 bytes/cycle of weight bandwidth. The data memory
has one 32-bit port (4 B/cycle), so a weight-streaming 4×4 array would sit at
≤25% utilization on AD. A 4-wide dot-product instruction fed by 32-bit loads
is already well matched to AD's bandwidth.

**Consequence 2: AD's weights don't fit on-chip anywhere we have.**
- Arty A7-35T: 50 BRAM36 = 225KB in total, against ≈266KB of weights (plus
  the core's own memories). It doesn't fit. An A7-100T (607KB BRAM, ~$314
  per CLAUDE.md) does, or the weights stream from the Arty's DDR3 (needs a
  MIG memory controller, a project of its own).
- sky130: the published OpenRAM macros are ≈0.14–0.19mm²/KB, so 266KB would
  be ≈38–51mm², several times the ≈10mm² chipIgnite user area. On the ASIC,
  AD weights would have to stream from off-chip (Caravel's SPI flash through
  the management core, or GPIOs) at a few MB/s: tens of milliseconds per
  inference, I/O-bound whatever the accelerator does.
- KWS (≈39KB) fits easily on the FPGA, and is borderline-feasible on the ASIC
  (≈20 × 2KB macros ≈ 5.7mm², *estimate*, if macros that size can be
  generated and verified; see docs/faster_memory_scope.md).

**Consequence 3: there is no hardware multiplier today.** RV32I has no MUL, so
a software INT8 MAC costs a shift-and-add multiply, ~30+ instructions
(*estimate*). AD on the bare core would take on the order of 10M cycles
(≈60ms at 178MHz). Any multiply hardware is a large win here, not only the
array.

## 2. Rough performance by stage (AD, *estimates*)

| Stage | Mechanism | Cycles / AD inference | Time @178MHz | vs Andes 0.84ms |
|---|---|---|---|---|
| none | software multiply | ~10M | ~60ms | 70× slower |
| A | `dot4` instruction (4 INT8 MACs/instr) + loads | ~200–300K | ~1.1–1.7ms | ~1.3–2× slower |
| B | 4×4 array, weights streamed from one 32-bit port | ≥66K (bandwidth floor) | ≥0.37ms | ~2× faster |
| B' | 4×4 array, 4 weight banks (16 B/cycle) | ~17K + overheads | ~0.1–0.2ms | ~4–8× faster |

Stage A alone gets close to the published FPGA entry. The FPGA (BRAM banks
are cheap) can show stage B'. On the ASIC, the weight I/O dominates AD
regardless, and KWS is the better showcase.

## 3. Recommended architecture

### Stage A — `dot4`: a SIMD MAC instruction (first)
- **Encoding:** custom-0 (opcode `0001011`), R-type:
  `cdot4[u|s] rd, rs1, rs2`: rd = Σ rs1.byte[i] × rs2.byte[i] (signed or
  unsigned INT8, 32-bit sum).
  - Accumulation is done with a following `add`. An accumulating form
    (rd += …) needs a third register-file read port; the internal-accumulator
    alternative adds state the flush logic must protect. Both are possible
    later, but the plain form fits the pipeline unchanged.
- **Datapath:** four 8×8 multipliers and a 4-input adder tree.
  - EX is already the core's critical stage (the SS limiter is the EX ALU at
    ≈11.3ns), so the unit should take 2 cycles: start in EX, result in MEM,
    handled as a long-latency result like a load. The existing load-use stall
    and forwarding rules then cover it; `LOAD_FMT_WB`'s "value exists only in
    WB" path is the pattern to reuse.
  - FPGA: 4 DSP48E1 (the A7-35T has 90).
- **Decode:** `decoder.sv` + `ex_alu_decode`; a new result-select arm.
- **Software:** inline asm (or a `.insn` directive) in the INT8 kernels; no
  compiler work needed yet (the LLVM TableGen work comes later, per CLAUDE.md).
- **Verification:** Sail doesn't know custom-0, so the Sail co-sim can't
  check it. A small Sail extension (Sail supports adding instructions) keeps
  the golden-model discipline, which I recommend. Otherwise, a C/numpy
  bit-exact reference with a directed and random testbench for the
  instruction, and Sail for everything else.
- **Also worth considering:** the standard **M extension** (MUL/DIV). It helps
  everything (CoreMark included), is checked by Sail and riscv-arch-test as
  is, and overlaps with the dot4 multipliers. It's CLAUDE.md's Step 3 anyway.

### Stage B — matrix unit (later)
- A 4×4 INT8 output-stationary systolic array (16 MACs, 32-bit accumulators),
  a requantize unit (INT32 → INT8: fixed-point multiplier + shift + clamp, per
  Jacob et al. 2018), and banked scratchpads (weights / activations /
  outputs).
- **Interface:** memory-mapped registers plus a "start/wait" custom
  instruction. The core has no CSRs or interrupts, so polling a status
  register is the simple first version. This needs an address decode in the
  load/store path (the core has no MMIO yet; UART bring-up needs the same
  decode, so build it once).
- **DMA** from main memory into the scratchpads, so loading tiles overlaps
  computing.
- **Sizing (*estimates*):** 16 MACs ≈ 0.05–0.1mm² on sky130 hd, plus
  scratchpads ≈ 0.3mm² per 2KB macro. Memory dominates the area. On the
  FPGA, a few hundred LUTs plus 16 DSPs plus BRAM banks: small against
  20.8K LUTs.

### BF16 (CLAUDE.md step 6) and softmax (step 7)
Out of scope until INT8 is end-to-end on a real model. BF16 MACs are
several times larger than INT8 ones; the separate-array plan in CLAUDE.md is
right.

## 4. Proposed order of work
1. **M extension** (MUL/MULH/DIV/REM): verified by Sail and riscv-arch-test
   with no new infrastructure. It immediately gives a sane INT8 software
   baseline.
2. **`dot4`** (stage A), with a Sail model extension and a bit-exact
   reference. Measure AD on the FPGA build: this is the first MLPerf-Tiny-
   comparable number.
3. **MMIO decode + UART** (Step 3 of CLAUDE.md's development stages), so
   the board, once there is one, can report results.
4. **Matrix unit + scratchpads + DMA** (stage B), aimed at KWS. Decide the
   FPGA board first (A7-100T if AD weights must be on-chip).
5. **Requantize, then full INT8 inference end-to-end;** BF16 after.

## 5. Decisions needed from you
- **Board:** stay on the A7-35T (AD weights must stream from DDR3 or be
  trimmed) or move to the A7-100T (AD fits in BRAM)?
- **ASIC showcase workload:** KWS (fits on-chip with ~20 macros) rather than
  AD (I/O-bound on Caravel)?
- **Order:** M extension first, as recommended, or straight to `dot4`?
- **Golden model:** extend Sail for the custom instructions (my
  recommendation), or a separate reference model?

Sources: [MLPerf Tiny Benchmark (arXiv 2106.07597)](https://arxiv.org/abs/2106.07597);
[Open-source FPGA-ML codesign for MLPerf Tiny (arXiv 2206.11791)](https://arxiv.org/pdf/2206.11791);
macro sizes from ~/tools/sky130_sram_macros LEFs;
[efabless/OL-DFFRAM](https://github.com/efabless/OL-DFFRAM).
