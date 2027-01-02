# Design Notes

Running log of reasoning behind design decisions, kept alongside the code so
the "why" doesn't have to be re-derived from scratch in a future session.
CLAUDE.md references this file for "full reasoning behind every decision" —
entries start from 2026-09-23 onward; earlier choices (toolchain, target
hardware, benchmark ladder) predate this file and are only captured at the
summary level already in CLAUDE.md.

## 2026-09-23 — Why the SV fundamentals map to the RV32I core

Working through Nandland-style fundamentals (AND gate, D flip-flop, next:
register file, FSM) before touching the RV32I core itself. Confirmed each
piece is a direct building block, not a disconnected exercise:

- **Combinational gates (AND gate)** -> ALU primitives. `AND`/`OR`/`XOR` and
  their immediate forms (`ANDI`/`ORI`/`XORI`) are real RV32I instructions;
  the ALU is these gate-level ops plus adder/shifter/comparator, selected by
  a mux. Same primitive also underlies every decoder/mux in instruction
  decode.
- **D flip-flop with sync reset** -> the state-holding primitive used
  everywhere: the Program Counter, pipeline registers between fetch/decode/
  execute/writeback, and each of the 32 register-file entries are this same
  `always_ff` + synchronous active-low reset pattern, just wider and usually
  with a write-enable added. The reset behavior (sync, active-low) is what
  will define the CPU's boot state — PC resets to the boot address.
- **Register file (next)** -> not a stepping stone, a named RV32I component:
  the `x0`-`x31` bank, `x0` hardwired to zero, two read ports + one write
  port (most RV32I instructions read two registers, write one).
- **FSM (after that)** -> the fetch/decode/execute control sequencer for a
  multi-cycle core (the Harris & Harris on-ramp before pipelining), and the
  same skill reappears in Stage 4 controlling the GEMM accelerator's
  MAC/DMA handshaking.

Verification notes worth keeping: Verilator's `BLKSEQ` lint check flags
blocking assignment (`=`) in any `always` block it heuristically treats as
"sequential," including a plain `#5 clk = ~clk;` clock generator that has
no real register semantics. Industry convention keeps `=` there (it's
stimulus code, not modeled hardware) and waives the warning locally with
`/* verilator lint_off BLKSEQ */` rather than switching to `<=` — see
`sim/tb_d_ff.sv`.

## 2026-09-26 — Port naming convention and register file decisions

**Naming convention.** All module ports follow the lowRISC/OpenTitan style:
direction suffixes `_i` / `_o` / `_io`, with active-low signals marked `_ni`
(e.g. `rst_ni`). Chosen because it is the most widely cited written style
guide in open-source RISC-V hardware; the small reference cores (PicoRV32,
SERV) use no systematic convention. Testbench-local signals keep their own
`r_` (driven) / `w_` (observed) prefixes, since the convention applies to
module port interfaces only.

**Register file (`rtl/regfile.sv`).**
- Built from 32 instances of a parameterized `d_ff #(.WIDTH(32))` inside a
  generate loop, rather than a single memory array, to reuse the flip-flop
  already verified in Stage 1. `d_ff` gained a `we_i` enable (hold by not
  assigning) and a `WIDTH` parameter.
- Write decode: each register's enable is `we_i && (waddr_i == i)`.
  Reads: array indexing on the 32 outputs (a 32-to-1 mux per read port).
- x0: the `i == 0` instance has its enable tied low, so it stays at the
  reset value 0 and ignores writes.
- Write-first bypass kept: when `we_i` is set, `waddr_i != 0`, and a read
  address equals `waddr_i`, the read returns `wdata_i` instead of the stale
  stored value. Not exercised by a multi-cycle core, but required once the
  core is pipelined (writeback and decode overlap in the same cycle).
- Considered a multi-cycle core first (no read/write overlap, so no bypass
  needed); skipped in favor of heading toward the pipelined core, since the
  CoreMark/MHz target needs it.
- Reset is synchronous, so registers are only defined after the first clock
  edge with `rst_ni` low; testbenches must assert reset first.

## 2026-10-03 — ALU

**Encoding.** `op_i` is a 4-bit binary code (10 ops fit in 4 bits; one-hot
would need 10 wires), chosen over one-hot since the control unit will hand
the ALU a compact field and `alu.sv`'s own `case` statement already does
the decode. `4'b0000` is unused; `default` and the unused codes above
`4'b1010` all return 0.

**Combinational, no clock/reset** — same category as `and_gate`, just wider
and with a `case` instead of a single `assign`.

**Signedness pitfalls (the two real bugs hit while building this):**
- `logic [31:0]` is unsigned by default even when the bits represent a
  negative two's-complement value. `>>>` (arithmetic shift) only sign-fills
  if its *left* operand is cast with `$signed(...)`; without the cast it
  silently behaves like `>>` (SRL) — no error, just the wrong answer for
  negative inputs. This is how SRA is implemented correctly in `alu.sv`.
- The same trap bit SLT: `$signed(a_i) < b_i` is not a signed comparison,
  because when a signed value is compared against a variable SystemVerilog
  still considers unsigned, the whole comparison is computed as unsigned —
  the cast on one side gets silently discarded. Both sides need
  `$signed(...)` for SLT to actually differ from SLTU. Caught by
  simulating `a=-1, b=1`: a true signed compare gives 1, the unsigned-only
  version gave 0.

**Shift amount** is masked to `b_i[4:0]` (5 bits), since shifting a 32-bit
value by more than 31 is meaningless and RV32I ignores the upper bits of
the shift operand. `tb_alu.sv` checks this explicitly (shift amount 36
behaves as 36 & 0x1F = 4).

**Not yet built:** branch comparison flags (`zero`/`lt`/`ltu`) — deferred to
the control unit design, since it's not yet decided whether the ALU
exposes them directly or a separate comparator handles branches. Also out
of scope: M-extension (mul/div) and the GEMM accelerator ops — separate
hardware per the build order in CLAUDE.md.

## 2026-10-03 — First working single-cycle core

`rtl/decoder.sv`, `rtl/imem.sv`, and `rtl/core.sv` wire the existing
pieces into a minimal single-cycle core that runs `sim/progs/basic_test.hex`
end-to-end (`sim/tb_core.sv`), checked via hierarchical references into
`regfile`'s own flip-flops (`DUT.u_regfile.gen_regs[N].reg_inst.q_o` — see
the regfile's own design-note for why a generate array can't be indexed
by a runtime variable).

**Block diagram, as it stands today** (everything in one clock cycle;
the only feedback path is `pc_next`, since there are no branches/jumps):

```
   +-----------------+  pc   +---------+  instr  +-----------+
   |  PC (d_ff, 32b, |------>|  imem   |-------->|  decoder  |
   |  always enabled)|       +---------+         +-----------+
   +-----------------+                          rs1,rs2,rd,imm,
         ^                                      reg_we,alu_src_b,alu_op
         | pc_next = pc + 4                        |    |    |
         | (only source of next PC —               v    v    |
         |  no branches/jumps yet)              +-----------+ |
         +--------------------------------------|  regfile  | |
                                                 | (2 read,  | |
                                                 |  1 write) | |
                                                 +-----------+ |
                                                 rdata1 rdata2 |
                                                   |      \    |
                                                   |    mux(alu_src_b):
                                                   |    rdata2 or imm
                                                   v         v
                                              +-----------------+
                                              |       alu       |
                                              +-----------------+
                                                       |
                                                  alu_result
                                                       |
                                                       v
                                        regfile.wdata_i (we_i=reg_we,
                                        waddr_i=rd) — same cycle, same
                                        instruction, writeback closes
                                        the loop.
```

**Bug found and fixed while wiring this up: `regfile`'s write-first
bypass caused a real combinational loop.** Confirmed with Verilator
(`UNOPTFLAT: Circular combinational logic`) by instantiating `regfile` +
`alu` the way `core.sv` needed to, for `ADD x1, x1, x2` (rd==rs1).
`alu.result_o` fed `regfile.wdata_i`, which — with the bypass active —
fed back into `rdata1_o`, which fed `alu.a_i`: a loop with no register
breaking it.

Root cause: the bypass is only safe when `wdata_i` is a stable,
already-registered value from an *earlier* instruction (a future
pipeline's writeback register). In a single-cycle core, read and write
belong to the *same* instruction in the *same* cycle, so `wdata_i` is a
live combinational signal still being computed from the very read it
would be forwarded into. There's also no real hazard to forward around
here — single-cycle has no pipeline overlap, so a plain (non-bypassed)
read correctly returns the pre-write value, which is exactly what an
instruction should see of its own not-yet-computed result.

Fix: added a `BYPASS_EN` parameter to `regfile` (default `1`, so the
existing pipelined-use-case default is unchanged). `core.sv` instantiates
it with `BYPASS_EN(0)`. `tb_regfile.sv` now runs a second DUT instance
with the bypass disabled, confirming it holds the stale value instead of
forwarding. Re-enabling it is future work, for when `wdata_i` is actually
a pipeline-registered value and the loop can't occur.

**Known limitations of this core, explicitly not addressed yet:**
- No branches, jumps, loads, or stores — `decoder.sv` only handles
  R-type/I-type ALU ops; anything else hits the `default` case
  (`reg_we_o=0`, otherwise harmless no-op).
- No way to stop: `pc` increments every cycle forever, with nothing to
  halt it (no HALT/WFI instruction, no done/valid signal — single-cycle
  by construction completes every instruction in exactly one clock edge,
  so there's nothing to detect).
- No way to load a program except `$readmemh` at elaboration time —
  simulation-only; a real board needs JTAG, a bootloader, or Vivado
  initializing block RAM from the bitstream.
- `imem` is combinational (no clock to read) — a real BRAM-mapped version
  will need a cycle of fetch latency, which nothing here accounts for.

## 2026-10-03 — First Yosys synthesis pass, and tooling notes

Scope decision (also reflected in CLAUDE.md): Yosys + nextpnr-xilinx
(F4PGA) is now the primary low-friction synthesis path, since Vivado
isn't installed yet and needs Windows. Vivado WebPACK remains the
reference tool for numbers that actually go in docs/metrics.md.

**Tooling gap found:** Yosys 0.33's built-in SystemVerilog parser
doesn't support `parameter string` — `imem.sv`'s `INIT_FILE` parameter
changed to an untyped parameter (the traditional Verilog way of doing
this, predating SV's `string` type). No behavior change; Verilator
accepts both forms identically.

**First resource numbers** (generic Xilinx 7-series synthesis,
pre-place&route, each module synthesized standalone against its own
ports):

| Module | Flip-flops | LUTs | Other |
|---|---|---|---|
| `regfile` (flattened) | 992 | 831 | 256 MUXF7 |
| `alu` | 0 | 461 | 22 CARRY4, 44 MUXF7/F8 |
| `decoder` | 0 | 6 | 1 MUXF7 |

Notable: `regfile` needed 992 flip-flops, not 1024 (32×32) — Yosys proved
`x0` is a provable constant zero (enable permanently tied to `1'b0`,
resets to 0, can never be written) and deleted those 32 flip-flops
entirely. Confirms the x0-via-tied-off-enable approach costs nothing in
real hardware, not just "behaves correctly" in simulation.

**`core` itself synthesized to 2 IBUF cells and nothing else** — its only
ports are `clk_i`/`rst_ni`, both inputs, so nothing inside has any
observable effect at the module boundary, and Yosys correctly deleted
the entire decoder/alu/regfile/PC as dead logic. A meaningful top-level
resource number needs `core.sv` to expose *some* real output first —
still an open design decision, not yet made.

**Caveats on the per-module numbers above**, so they aren't over-read
later: IBUF/OBUF counts are artifacts of synthesizing each module
standalone (its internal wires look like chip I/O pins to the tool in
isolation); these are pre-place&route estimates, not Vivado's final
packed numbers; and `imem`/memory in general isn't measured here at
all — it needs a BRAM-aware inference step, not LUT-based synthesis.

## 2026-10-03 — F4PGA toolchain installed, Makefile-driven FPGA flow

**Scope change (also reflected earlier in CLAUDE.md):** pipecleaning the
FPGA and ASIC tool flows end-to-end, on modules that are already correct
and tested, took priority over ISA completeness for this stretch of work.
Functional work (branches/jumps/loads/stores, core.sv's fetch timing)
resumes separately.

**F4PGA install.** Miniconda + the `xc7` conda environment + Xilinx
7-series architecture definitions, installed per the official
f4pga-examples repo's current docs (`~/opt/f4pga/xc7/{conda,share}`,
~24GB total). Real issue hit and fixed: Anaconda now requires explicitly
accepting Terms of Service for the default channels before a
non-interactive `conda env create` will proceed — failed silently the
first time because the failure was piped through `tail` and only
`tail`'s exit code got checked, not conda's. Fixed with `conda tos
accept`, and now always capturing real exit codes separately from any
piped command.

**Proven against a real F4PGA example first** (`xc7/pulse_width_led`,
`TARGET=arty_35`): full synth -> pack -> place -> route -> bitstream
produced a valid `top.bit` tagged for `xc7a35tcsg324-1` — confirms the
toolchain itself works before trusting it against our own RTL.

**Top-level `Makefile`**, `make fpga [TOP=<module>]` / `make asic`:
- Each target has a `check-*-env` prerequisite that validates the
  resolved environment (paths exist, TOP is known) before running
  anything, failing with a specific remedy rather than deep inside the
  toolchain.
- `F4PGA_INSTALL_DIR`/`FPGA_FAM` must be `export`ed (plain Make variables
  aren't visible to the child processes a recipe spawns — hit this as a
  real bug: without `export`, F4PGA's Python/TCL wrappers silently fell
  back to a hardcoded `/usr/local/xc7/share/...` path instead of our
  actual install).
- Explicit per-module source lists (`SRC_alu`, `SRC_regfile`, ...), not a
  glob over `rtl/*.sv` — `imem.sv`'s `$readmemh` path is relative to
  `sim/`, and `core.sv` has no observable I/O yet, so a glob would let
  unrelated modules' issues break targets that should work fine.

**Place/route/bitstream need a PCF (pin-constraints file); synth+pack is
the right bar for now.** F4PGA's non-QuickLogic placement step
unconditionally tries to generate `constraints.place` from a PCF, and
silently produces nothing usable when none is given — VPR then crashes
with "Cannot open constraints file" right after printing what looks like
a normal completion line. `and_gate`/`d_ff`/`alu`/`decoder`/`regfile`
have no real board pin to map their ports to, so inventing fake pin
assignments just to force a bitstream out wouldn't prove anything true.
`make fpga` therefore stops cleanly after synth+pack by default (exit 0,
clear message) and only runs the full flow when `PCF=<file>` is passed —
meant for once a module (`core.sv`, once it has real Arty A7 I/O) has
pin constraints actually worth having.

All five current modules (`and_gate`, `d_ff`, `alu`, `decoder`,
`regfile`) build cleanly through `make fpga TOP=<module>`. Noted in
passing: `regfile`'s VPR packing step retried several times
("impossible to route within proposed BLK-TL-SLICEL cluster" on one of
the 32 `gen_regs` instances) before succeeding — not a bug, just VPR's
normal clustering heuristic working harder on a 32-way structure; worth
knowing if a future build seems to hang rather than fail.

## 2026-10-04 — OpenLane 2 / Nix installed, ASIC flow proven end-to-end

**Install.** Nix (Determinate Systems installer, with OpenLane's own
binary cache pre-configured) + a git checkout of `efabless/openlane2` at
`~/tools/openlane2`. Plain `pip install openlane` is explicitly not
supported by OpenLane's own docs ("version mismatches" against the
pinned OpenROAD/Magic/Netgen/KLayout versions) — Nix is the real
supported path on Linux, not a preference call.

**Proven against OpenLane's own smoke test first** (`openlane
--smoke-test`, full RTL-to-GDSII on a bundled reference design): DRC,
LVS, and Antenna all passed. Confirms the toolchain works before
trusting it against our own RTL — same discipline as the FPGA side.

**Against our own RTL** (`asic/<module>/config.json`, SKY130, via
`openlane <config.json>` inside `nix-shell`):
- **`alu`** (no `CLOCK_PORT` needed — purely combinational): clean pass,
  DRC + LVS + Antenna all ✅. This is now the default `make asic` target,
  same role `alu` plays for `make fpga`.
- **`regfile`** (`d_ff.sv` + `regfile.sv`, `CLOCK_PORT=clk_i`): DRC and
  LVS passed; **Antenna failed**, even after OpenLane's automatic
  diode-insertion repair step ran. A real, known class of manufacturing
  concern (charge buildup on long floating metal before it reaches a
  protected gate) — not investigated further yet, since this is a
  pipeclean exercise, not a tapeout. Worth revisiting (routing/antenna
  rule tuning) if this project ever targets a real shuttle.
- **`d_ff`** alone: hit `PDN-0185: Insufficient width` — the default
  floorplan auto-sizing for a single 1-bit flip-flop is too small to
  legally fit a power-distribution-network strap. A genuine minimum-
  geometry corner case for trivially small designs, not a real
  blocker — fixable with an explicit `DIE_AREA` override, not done since
  `regfile` already exercises the same cells at a usable size.

**Top-level `Makefile`**, `make asic [TOP=<module>]`: mirrors `make fpga`
exactly — a `check-asic-env` prerequisite validates Nix and the
`openlane2` checkout exist before running anything, then `nix-shell
--run "openlane <config>"` runs the real flow and the final GDS path is
printed. `NIX_INSTALL_DIR`/`OPENLANE2_DIR` follow the same `export ?=`
pattern as the FPGA env vars (defaults match this install; override if
installed elsewhere).

`asic/*/runs/` is gitignored — a single run can be hundreds of MB
(`regfile`'s was ~766MB) and is fully reproducible from `config.json` +
the RTL.

## 2026-10-04 — Benchmark workload decision: MLPerf Tiny (AD, then KWS)

Reconsidered the original "1D CNN" framing (motivated by RadioML) against
the actual goal: comparing against a chip we have no access to (TPU v1),
on normalized metrics, with a real cross-vendor leaderboard to anchor to.

**Why not a direct TPU v1 comparison.** No access to TPU v1 silicon, and
even with access, raw-throughput comparison across a 28nm-vs-our-process
gap and a 256x256-vs-4x4 array-size gap would be meaningless — the
numbers differ by orders of magnitude for reasons unrelated to
architecture quality. Comparison has to be on normalized metrics
(TOPS/W, MXU utilisation %, roofline position), stated alongside the
process-node gap explicitly, not hidden.

**RadioML researched first.** Real dataset (DeepSig RadioML2016/2018),
genuinely a 1D CNN over raw I/Q samples — the closest match to the
original framing. Real FPGA accelerator papers exist (FINN streaming
architectures, RFSoC implementations: ~30k classifications/sec, ~30us
latency). But each paper picks its own model/quantization/FPGA — no
standardized methodology, so "benchmark against RadioML" means
comparing against one paper's specific numbers, not a leaderboard.

**MLPerf Tiny is the actual industry-standard answer.** Real
cross-vendor benchmark suite (MLCommons, 50+ organizations), with a
published methodology and real multi-chip results. Checked the actual
model architectures (ar5iv.org/abs/2106.07597) rather than assume:
neither of its relevant tasks is a literal 1D-CNN-over-raw-samples —
Keyword Spotting (DS-CNN, 38.6K params) is a 2D depthwise-separable CNN
over an MFCC spectrogram, and Anomaly Detection (deep autoencoder,
270KB) is pure fully-connected, no convolution at all. This moves away
from the original "1D CNN" framing, but both are GEMM-mappable the same
way TPU v1 itself executes CNNs (matrix multiply, not literal 1D/2D
conv hardware) — arguably a *better* match to "what TPU v1 was actually
benchmarked on" than a genuine 1D conv would be.

**Decision: Anomaly Detection first, Keyword Spotting second.** AD is
pure FC — literally a stack of matrix-vector multiplies, the simplest
possible thing to map onto a MAC/systolic-array accelerator, with no
convolution addressing complexity (im2col, strides) to get right
before anything else works. KWS is the real-conv follow-up once that
exists, and has the deeper comparison pool.

**Real numbers already exist to compare against** — pulled from
MLCommons' own MLPerf Tiny v1.4 results sheet (docs.google.com/spreadsheets,
linked from mlcommons.org/benchmarks/inference-tiny):

| Submitter | Hardware | KWS latency | AD latency |
|---|---|---|---|
| Qualcomm | Snapdragon 8 Elite Gen5 | 0.07 ms | 0.07 ms |
| Renesas | Cortex-M85+M33 w/ Ethos-U55 NPU | 0.11 ms | 0.13 ms |
| STMicroelectronics | NUCLEO-H7A3ZI-Q | 11.45 ms | 1.17 ms |
| STMicroelectronics | NUCLEO-L4R5ZI-P | 43.40 ms | 4.79 ms |
| DeepGate | Cortex-M7 (NUCLEO-H7A3ZI-Q) | 14.24 ms | 1.37 ms |
| **Andes** | **AX27 on Kintex-7 FPGA (ADP-XC7K160/410)** | **4.09 ms** | **0.84 ms** |
| Andes | AX46MPV on Xilinx Virtex UltraScale+ | 62.05 ms | 2.43 ms |

The Andes FPGA entry is real precedent: an FPGA-based submission already
exists in this exact leaderboard, so an eventual FPGA submission of our
own isn't inventing a new comparison category. Energy/accuracy columns
weren't populated in what was pulled — worth revisiting if TOPS/W
comparison becomes the active work.

**FPGA board, separately researched.** Arty A7-35T (CLAUDE.md's original
target) is discontinued (DigiKey lists it obsolete); used units are
scarcity-priced on eBay (~$225, *above* historical new MSRP). Arty
A7-100T (same family, same form factor, bigger FPGA) confirmed
available new direct from Digilent for $314. Our F4PGA Makefile already
supports `arty_100` as a target with zero additional tooling work
(`common.mk` already has `TARGET=arty_100 -> xc7a100t_test /
xc7a100tcsg324-1`). Decision deliberately deferred: board choice should
follow from the real accelerator's resource estimate, not precede it.

## 2026-10-12 — Branches (BEQ/BNE/BLT/BGE/BLTU/BGEU)

First instruction class that gives `pc_next` a second possible source —
everything before this was straight-line `pc + 4`, always.

**Architecture decision: branches reuse the ALU, no dedicated
comparator.** This was deliberately left open in `alu.sv`'s own design
notes ("not yet decided whether the ALU exposes [flags] directly or a
separate comparator handles branches"). Resolved by noting `alu.sv`
already has everything needed: `BEQ`/`BNE` map to `ALU_SUB` (equal <=>
result is zero), `BLT`/`BGE` to `ALU_SLT`, `BLTU`/`BGEU` to `ALU_SLTU`
(result is 0 or 1 — nonzero means "true"). `decoder.sv` picks the op;
`core.sv` reads `alu_result` and a `branch_taken_on_zero_o` bit from the
decoder to get taken/not-taken. No new comparator hardware, and it
reuses comparison logic that already exists rather than duplicating it.

**`decoder.sv`**: new `OPCODE_B_TYPE` (`1100011`), new outputs `branch_o`
and `branch_taken_on_zero_o`. `imm_o` is now opcode-dependent (I-type
sign-extend vs. B-type reassembly), split into `imm_itype`/`imm_btype`
wires muxed by opcode, since a signal can't have two drivers. funct3
010/011 under this opcode are reserved (not valid branches) — `branch_o`
stays 0 there, same safe-default philosophy as the unimplemented-opcode
case. Verified against the official bit layout (not memory) before
writing: `instr[31]=imm[12]`, `instr[30:25]=imm[10:5]`,
`instr[11:8]=imm[4:1]`, `instr[7]=imm[11]`, `imm[0]` always 0 (branch
targets are 2-byte aligned, same alignment argument as `imem.sv`'s
dropped `addr_i[1:0]`, one bit instead of two here).

Also worth noting, caught while writing `tb_decoder.sv`'s branch tests:
`rd_o` (`instr_i[11:7]`) still decodes to a real value for B-type
instructions, since that bit range overlaps `imm[4:1]`/`imm[11]` — same
"deterministic garbage, harmless because unused" situation as R-type's
`imm_o`, just the other field this time. `reg_we_o=0` for every branch
regardless, so nothing ever reads it.

**`core.sv`**: `alu_is_zero = (alu_result == 0)`, `branch_taken = branch
&& (branch_taken_on_zero ? alu_is_zero : !alu_is_zero)`, `pc_next =
branch_taken ? (pc + imm) : (pc + 4)`. Also gained an `INIT_FILE`
parameter passed through to `imem`, so testbenches other than
`tb_core.sv` can load a different program without touching `imem.sv`'s
own default.

**Verification.** `tb_decoder.sv`: all six branches plus both reserved
funct3 encodings, against hand-computed real B-type encodings (not
guessed) — confirms the bit-layout reassembly and the SUB/SLT/SLTU +
`branch_taken_on_zero_o` mapping are both correct. `tb_core_branch.sv`
(new, `sim/progs/branch_test.hex`): a real loop — `x1` sums `5+4+3+2+1`
via a backward `BNE`, which can only come out to 15 if the branch was
actually taken 4 times and correctly not-taken on the 5th check. A
single straight-line program (like `tb_core.sv`'s) couldn't distinguish
working taken/not-taken logic from logic that's silently always one or
the other — this is why a second, loop-shaped program was worth adding
rather than extending the first one.

**Not yet done**: JAL/JALR (unconditional jumps — different, worse
immediate scrambling, and they write `pc+4` into `rd`, which needs a new
mux on `regfile`'s write data). Loads and stores also still unimplemented.

## 2026-10-12 — Jumps (JAL, JALR)

Verified J-type's bit layout against the official spec before writing
anything — good thing: one search result claimed JAL's opcode was
`1110111`, which is self-contradictory with the `0x6F` it also claimed
in the same sentence. Confirmed against docs.riscv.org directly: JAL is
`1101111` (0x6F), JALR is `1100111` (0x67) + `funct3=000`.

**JAL** (J-type, target = pc + imm): no ALU involvement at all — the
target doesn't depend on any register. **JALR** (I-type, target =
(rs1+imm) with bit 0 forced to 0): reuses the ALU exactly the way an
ordinary `ADDI` would (`alu_src_b_o=1`, `alu_op_o=ALU_ADD`), so
`alu_result` already holds `rs1+imm` with zero new ALU logic — the
third time this project has reused the ALU for something other than
"compute a value to write to a register" (branches were the first;
this and JALR's target calc specifically are the second).

**The one genuinely new piece: both instructions write `pc+4` into
`rd`, not the ALU's result.** Every instruction before this wrote
`alu_result` to `regfile`. Added a new mux on `regfile`'s `wdata_i`:
`(jal || jalr) ? pc_plus_4 : alu_result`. `core.sv`'s `pc_next` is now a
3-way priority mux: JALR's target (from `alu_result`, bit 0 cleared) >
JAL or a taken branch (both target `pc+imm`, just a different `imm_o`
already selected by `decoder.sv`) > ordinary `pc+4`.

**Decode curiosity, same pattern as before**: J-type has no `rs1`/`rs2`
fields at all — those bit ranges are entirely repurposed for the
scattered immediate. `decoder.sv`'s unconditional `rs1_o`/`rs2_o`
assigns produce real-but-meaningless values for JAL, same "harmless
because unused" situation as R-type's `imm_o` and B-type's `rd_o`.

`imm_o`'s opcode-based mux is now 3-way (I-type default / B-type /
J-type) — moved from a continuous-assign ternary to a small dedicated
`always_comb` `case`, since a ternary chain for three options was
getting harder to read than a `case`. JALR deliberately falls into the
I-type default bucket for its immediate, since its layout is the
ordinary contiguous one — no J-type decode needed for it at all.

**Verification**, same two-level split as branches:
- `tb_decoder.sv`: both JAL (including one negative-offset case to
  exercise the 21-bit sign extension) and JALR, plus an invalid
  `funct3` under the JALR opcode (reserved, same philosophy as the
  branch `funct3` 010/011 case) — all against hand-computed real
  encodings, not guessed.
- `tb_core_jump.sv` (new, `sim/progs/jump_test.hex`): a real call/return
  — `JAL` into a "function," which does something, then `JALR` back.
  The return `JALR` deliberately uses `JALR x0, 1(x1)` where `x1=4`
  (even): the raw sum `4+1=5` is odd, so landing correctly on address 4
  only happens if bit 0 is actually being cleared, not coincidentally
  already zero. Confirms `JAL` saves the right return address AND
  `JALR` computes and lands on the right target, together, in the
  pattern a real compiler would actually generate.

**Not yet done**: loads and stores are the only RV32I base instructions
left unimplemented.

## 2026-10-12 — Loads and stores (LB/LH/LW/LBU/LHU, SB/SH/SW)

Verified S-type's bit layout and the LOAD/STORE opcodes/funct3 values
against the official spec before writing anything, same discipline as
branches and jumps.

**New module: `rtl/dmem.sv`** — the first memory in this project that's
both readable and writable, and the first with real byte-level
addressing (`imem.sv` only ever reads whole aligned words). Combinational
read (same simplification as `imem.sv`), synchronous write (same timing
as `regfile`'s flip-flops). Deliberately has no `rst_ni` at all: unlike
`regfile` or the PC, there's no architectural requirement for memory
contents to reset to anything — real RAM is undefined until written,
and giving it a reset would be modeling something that isn't true.
`size_i` (00/01/10 = byte/halfword/word) is passed straight through from
`funct3[1:0]` with no translation — `LB`/`LH`/`LW`'s `funct3` already
happens to encode size in exactly that position.

**A real new technique: write masking.** A byte store must not disturb
its neighboring bytes — `always_ff` only assigns the specific byte(s) an
access actually touches, nothing else. Verified directly in
`tb_dmem.sv` before touching `decoder.sv`/`core.sv` at all: write a known
word, overwrite one byte (or halfword) in the middle, confirm only the
targeted bytes changed. Also verified little-endian byte ordering
explicitly (byte 0 is the least-significant byte) — caught one bug in my
own test here (mis-tracked which byte position held which value; fixed
the test, not the module, after recomputing by hand).

**Effective address reuses the ALU a third time**: `rs1 + imm` for both
LOAD and STORE is computed by `alu_result`, exactly the same ADD as
`JALR`'s target and an ordinary `ADDI`. Store data is always `rs2`
(S-type keeps `rs2` in the standard position) — never the ALU's result.

**Sign vs. zero extension lives in `core.sv`, not `dmem.sv`.** `dmem`
only returns raw, zero-filled bits — it has no opinion on signedness.
`decoder.sv` decides (`mem_load_unsigned_o`, set from `funct3[2]`: 0 for
`LB`/`LH`, 1 for `LBU`/`LHU`), and `core.sv` does the actual extension in
a small `always_comb` before feeding `regfile`'s now-three-way write-data
mux: `pc+4` (jumps) > load data (reads) > `alu_result` (everything else).

**A real decoder bug caught by the test, not by inspection**: in
`OPCODE_LOAD`'s case, `alu_src_b_o`/`alu_op_o` are set unconditionally
before the `funct3` sub-case runs, so a reserved `funct3` (011/110/111)
leaves them at `1`/`ALU_ADD` rather than the top-level default — this
turned out to be *my test's* wrong expectation, not a decoder bug
(nothing ever reads `alu_result` for an instruction with `mem_read_o=0`
and `reg_we_o=0`, so the value is genuinely harmless), but it's exactly
the kind of thing worth catching by running it rather than assuming.

**Verification**: `tb_dmem.sv` in isolation first (write-masking,
little-endian order, before anything else touches it) — the only module
in this project tested standalone *before* decoder/core integration,
since getting memory semantics wrong would be much harder to debug once
buried under decode logic. `tb_decoder.sv` covers all 5 load variants, 3
store sizes, and both reserved-`funct3` cases, against hand-computed
real encodings. `tb_core_loadstore.sv` (new, `sim/progs/loadstore_test.hex`)
runs real store/load round-trips through actual memory, proving both the
byte and halfword sign/zero-extension code paths end to end — not just
assuming one implies the other, since they're separate `case` arms in
`core.sv`.

**RV32I status**: branches, jumps, loads, and stores are all implemented
and tested. The only RV32I base instructions still missing are `LUI`/
`AUIPC` (U-type) — not part of the branches/jumps/loads/stores/SIMD-MAC
sequence this stretch of work was scoped to.

## 2026-10-13 — dmem's read is now synchronous; core.sv's first stall

Started investigating a real SRAM macro for ASIC tapeout (see next entry)
and found, from the macro's own real behavioral model, that its read is
registered (`dout0 <= mem[addr0]` on `posedge clk0`), not combinational.
This is universal to real SRAM, not a property of this one macro — the
same reason `imem.sv`'s "known limitation" comment has said "real BRAM
needs a clock to read" since it was first written. Using any real memory
macro means confronting this for real, not deferring it further.

**`dmem.sv`'s read changed from `always_comb` to `always_ff`.** Same
write-masking/little-endian behavior as before, just one cycle of read
latency now. `tb_dmem.sv` updated to wait a clock edge before sampling a
read (same shape as `tb_d_ff.sv`'s `check_q`).

**`core.sv` gained its first stall — `load_wait`/`load_stall`.** Every
instruction before this always advanced the PC and wrote back every
single cycle, no exceptions; this is the first deviation. Mechanism:
when a LOAD's address is first issued (`mem_read && !load_wait`), hold
the PC in place and suppress that instruction's own (not-yet-ready)
register write. Since the PC didn't move, the exact same instruction
gets fetched and decoded again next cycle — `load_wait` is now 1, so
`load_stall` is 0, and this second pass is the one that actually
completes (write lands, PC advances). Nothing needs to be latched
across the two cycles: re-decoding the same instruction a cycle later
reproduces the same `rs1`/`rs2`/`imm`/effective-address for free, cheap
combinational re-evaluation rather than a dedicated pipeline register.
Stores are unaffected — their write path was already synchronous,
same timing as before.

**Every load now costs 2 cycles instead of 1.** Updated `tb_core_loadstore.sv`
(11 instructions, 5 loads → 16 cycles, was 11) and `tb_core_gcc.sv`
(1 load × 4 loop iterations → 28 cycles, was 24). Both still pass with
no other changes — confirms the stall mechanism is transparent to
everything that isn't a load.

## 2026-10-13 — Real GCC output run on the core; flow progress

Installed `gcc-riscv64-unknown-elf` (bare-metal ELF target, not the
Linux-userspace `riscv64-linux-gnu` variant — matches CLAUDE.md's
bare-metal C goal) and compiled three representative C functions at
`-march=rv32i -mabi=ilp32 -O2` (`sw/examples/`):

- **`sum_array`** (plain reduction loop, pointer parameter): compiles
  entirely to instructions already implemented (`ADD`, `ADDI`, `SLLI`,
  `LW`, `BNE`/`BGE` via the `blez`/pseudo-ops, `JALR` via `ret`). Spliced
  the *actual compiled bytes* (not reimplemented) after two hand-written
  `ADDI`s standing in for argument setup, and ran it through
  `tb_core_gcc.sv` — real GCC output, running correctly on this core,
  producing the right answer (100 for `{10,20,30,40}`).
- **`dot_product`** (the actual shape of MLPerf Tiny's Anomaly Detection
  autoencoder — FC layers are dot products): needs a call to `__mulsi3`
  (software multiply), since there's no `M`-extension. Concretely
  validates the GEMM-accelerator plan: the alternative to this call is
  either a full hardware multiplier on the scalar core or custom
  accelerator instructions — not a free "just use `*`".
- **`global_array`** (extern global, so the compiler can't optimize
  through it): needs `LUI` for PC-relative-ish addressing of static
  data. First real-code confirmation that `LUI`/`AUIPC` (the one
  remaining RV32I base gap) isn't just an ISA-completeness checkbox —
  it's hit by any code touching global/static data, which is common.

**Flow progress**: added `dmem` to the Makefile's FPGA targets (`make
fpga TOP=dmem`) and re-verified all 6 FPGA targets, including `decoder`
after its growth across branches/jumps/loads/stores — all still pass
synth+pack cleanly. Also added an initial `asic/dmem/config.json`, which
led directly into the next entry.

## 2026-10-13 — dmem_sram: real SRAM macro wrapper, verified in simulation

New `rtl/dmem_sram.sv`: four parallel instances of a real OpenRAM-
generated sky130 SRAM macro (`sky130_sram_1kbyte_1rw1r_8x1024_8` — 8-bit
wide, 1024-deep, confirmed via its actual behavioral model fetched to
`asic/dmem_sram/macro/`, not assumed), one per byte lane of a 32-bit
word. This is the real fix for the ASIC timing violation found
pipecleaning the flow: the original `dmem.sv`-as-ASIC-target needed a
~1024-to-1 combinational mux to assemble `rdata_o`; here, each lane's
address decode happens inside the already-characterized macro, and the
only logic actually synthesized is a 4-way lane-select mux.

**Real capacity gain, not a tradeoff**: 4 lanes x 1024 deep = 4096
bytes, 4x `dmem.sv`'s 1024-byte simulation/FPGA version — using the
macro's full depth per lane was "free" once paying for 4 lanes' width
to support halfword/word access at all; using only 256 of each 1024
depth (to match 1024 bytes exactly) would have wasted 75% of
already-committed macro area for no benefit.

**Real constraint, confirmed and accepted, not worked around**:
halfword/word accesses must be naturally aligned — a multi-byte access
can't cross a word boundary, since all 4 lanes share one word address.
`dmem.sv` (flip-flop array) has no such restriction; this is standard
for real memory subsystems (plenty of real embedded cores don't support
misaligned access at all), and nothing in `decoder.sv`/`core.sv`
currently generates a misaligned access anyway.

**Two real bugs caught by actually simulating against the macro's real
model, not assumed correct from the design on paper:**
1. **`din0` routing.** Assumed each lane should take a fixed slice of
   `wdata_i` (`wdata_i[8*i+:8]`) — correct for a word store (every lane
   active), wrong for byte/halfword stores, where the data always sits
   in `wdata_i`'s *low* bits regardless of which lane it targets (same
   contract as `dmem.sv`: `mem[addr]<=wdata_i[7:0]` for a byte, not
   shifted to match the address). `tb_dmem_sram.sv`'s neighbor-safety
   checks caught this directly — the newly-written byte read back as
   `0x00` instead of the intended value.
2. **Testbench timing, not the module.** `check_read` only waited one
   `@(posedge clk)` before sampling (same shape as `tb_dmem.sv`), but
   the macro's own internal mechanism (posedge captures the address,
   the actual read happens at the *following* negedge, within that
   same cycle) means a second full posedge is needed before the result
   is reliably settled from a testbench driving addresses procedurally.
   `core.sv`'s own `load_wait` already has this shape naturally (present
   address one cycle, use the result the next); a testbench calling
   `check_read` back-to-back has to mirror it explicitly, which the
   first attempt didn't.

**Not yet done**: the actual OpenLane macro integration (`EXTRA_LEFS`/
`EXTRA_GDS_FILES`/`EXTRA_LIBS`, macro placement, `FP_PDN_MACRO_HOOKS`
for power, and the documented sky130-SRAM DRC-false-positive
workaround) — still need the macro's LEF/GDS/LIB views, only the
behavioral verilog model has been fetched so far. `core.sv` doesn't use
`dmem_sram` yet either; today's work only proves the wrapper itself is
correct in isolation.

## 2026-10-14 — dmem_sram through the real OpenLane ASIC flow: result

Ran the full flow (asic/dmem_sram/config.json) against the real
sky130_sram_1kbyte_1rw1r_8x1024_8 macro end to end -- synthesis through
GDS stream-out and signoff checks. This is the first time a real
hard macro has gone through place-and-route in this project, and the
first real evidence the dmem.sv-timing-violation fix (see the
2026-10-13 entry) actually works, not just in theory.

**What passed cleanly:**
- Synthesis, floorplan, macro placement (4 macros, explicit
  macro_placement.cfg), PDN generation, global + detailed routing,
  GDS stream-out (both Magic and KLayout) -- no errors.
- Post-PnR STA: zero setup violations, zero hold violations, zero max
  slew/max cap violations, across all 9 PVT corners. This is the
  actual proof the architectural fix worked: the exact same class of
  path (dmem's read) that drove -370ns of slack on a 10ns clock with
  the flip-flop array now closes cleanly with room to spare.
- IR drop: ~0.03% on both vccd1/vssd1 -- healthy power delivery.
- KLayout DRC: 0 errors.
- Illegal overlap: clear.

**Flagged, investigated, and understood as tool artifacts, not real
design defects:**
- Magic DRC: 11,328,581 "errors," all a single rule (li.3 local
  interconnect spacing), all at coordinates inside the macros' own
  footprint -- i.e. inside geometry OpenRAM already generated and
  signed off, that Magic's generic sky130 ruleset doesn't understand
  the way a macro-aware flow would. Strong corroborating evidence this
  is a false positive, not real: KLayout DRC on the *same* layout
  found zero. This is the documented sky130-SRAM-macro DRC caveat
  anticipated before starting this integration, now actually
  confirmed rather than assumed.
- LVS (Netgen): "5 errors," but critically: 0 unmatched pins, all
  cell pin lists equivalent, all device classes equivalent, and 441
  devices match exactly on both sides. The only mismatch is a net
  *count* (545 vs 549) and comes entirely from disconnected-node notes
  on filler/decap/tap cells (sky130_fd_sc_hd__fill_*, decap_*,
  tapvpwrvgnd_1) -- cells whose VPWR/VGND connect through the PDN
  straps, not through the extracted schematic netlist's net list the
  same way. This exact pattern is a known, common netgen/OpenLane
  artifact for designs using standard automatic fill/decap insertion,
  not a functional connectivity bug in dmem_sram's own logic.

**Flagged and still a real, open item:**
- Antenna violations: 9 pin / 6 net violations survived OpenROAD's
  automatic antenna repair pass (met1/met2/met5, "side area" ratio
  violations on long, non-macro-internal routed segments). Unlike the
  two items above, this isn't corroborated as a tool artifact -- it's
  a real routing-stage result, most likely from how the 4 large
  macros reshape routing congestion/segment length around them. Fixable
  in principle (more antenna-repair iterations, floorplan/placement
  tuning, or adding antenna diodes), but not yet resolved. This is the
  next thing to dig into, not something to wave away like the DRC/LVS
  items above.

**Net assessment**: the macro-integration architecture itself is
proven -- the hard part (can a real SRAM macro be placed, routed, and
timing-closed in this flow at all) is now a yes, confirmed by an
actual run, not a plan. What's left before calling dmem_sram
tapeout-clean is the antenna violations specifically, plus (separately,
not yet started) wiring this into a real top-level with core.sv and
getting the LVS unmatched-net count to exactly zero rather than relying
on the "it's just fill cells" read -- worth confirming with a netgen
LVS run that explicitly excludes power nets from the comparison, which
would make that argument airtight instead of inferred from the report.

## 2026-10-14 — Closed the core+dmem_sram simulation gap; dug into antenna violations

**Simulation gap closed**: added tb_core_loadstore_sram.sv -- the whole
core, with USE_SRAM_DMEM=1, running the same loadstore_test.hex program
as tb_core_loadstore.sv, against the real macro model. All 5 checks
pass. Before this, the SRAM path had only been verified in two
disconnected pieces (dmem_sram.sv alone in tb_dmem_sram.sv; core.sv's
default dmem.sv path after adding the parameter) -- never the actual
combination the real chip would use.

**Antenna violations: root-caused and substantially fixed.** The
2026-10-13 run's 9 pin / 6 net antenna violations were all on
synthetic single-driver buffer chains (wire97, load_slew158, etc.) --
the classic signature of a long point-to-point route that still
overflows antenna ratio even after a slew-repair buffer. The macro
placement at the time put all 4 SRAM macros in a 1x4 row spanning
~2000um; any shared control logic (lane_sel decode, byte_sel_reg/
size_reg, the din0 muxes -- everything that fans out to all 4 lanes)
is necessarily far from at least one macro in that layout, no matter
where placement puts it.

Fix: rearranged the 4 macros into a 2x2 grid (asic/dmem_sram/
macro_placement.cfg), shrinking DIE_AREA from 2200x700 to 1150x1120 to
match. Result: 9 pin / 6 net violations -> 2 pin / 2 net, and the
remaining two have lower severity (max ratio 1.74 vs 3.04 before).
Confirms the row-layout WAS the dominant cause, not routing congestion
in general.

Tried, didn't help: bumping GRT_ANTENNA_ITERS 3->10 and
GRT_ANTENNA_MARGIN 10->25 on top of the 2x2 grid -- identical result,
same 2 violations, same ratios. These two are a genuine residual, not
something automatic repair/diode insertion can reach by trying harder
within OpenROAD's own antenna-fixing pass; they're now driven by
direct logic-gate fanout (sky130_fd_sc_hd__mux2_2/mux2_8 and a B2 pin
on a 2-input gate), not the macro-distance pattern, so the next lever
would be manual diode placement or floorplan/placement tuning targeted
at those two specific cells -- not attempted yet.

Re-ran the full flow with the 2x2 grid + bumped antenna knobs:
**timing still closes perfectly cleanly** (zero setup/hold/slew/cap
violations, all 9 corners) -- the antenna fix cost nothing on timing.
DRC (11.3M Magic / 0 KLayout) and LVS (5 errors, 0 unmatched pins, 1
unmatched net) are unchanged from the 2026-10-13 run, as expected --
both are properties of the macros/fill cells, not the floorplan
layout, so a placement change correctly didn't move them.

**Updated net assessment**: antenna violations go from "a real open
item" to "a real, much smaller open item" -- 2 violations left,
understood, with a specific next step (manual diode insertion or
targeted placement nudge on the 2 named cells) rather than a vague
"needs more work."

## 2026-10-15 — Scoping the real path to tapeout: Caravel, packaging, and bring-up

Explicitly deferred the "expand scope to the full pipelined core + GEMM
accelerator" question (per CLAUDE.md's existing scale-mismatch note) and
instead researched what a REAL, smaller-scope tapeout submission would
concretely require end to end -- not just the RTL-to-GDSII flow already
run on dmem_sram, but everything after it. No RTL/flow changes this
session; this is a research-and-decide checkpoint.

**Shuttle choice, now concrete, not hypothetical**: Tiny Tapeout's tiles
are ~160x100um (0.016mm^2) -- roughly 50x too small for even dmem_sram
alone (0.829mm^2 of logic+macro). Not viable for anything built so far.
**efabless ChipIgnite** is the real option: sky130, ~$9,750/submission,
10mm^2 total project area, includes ~100 packaged QFN parts (or more
WCSP parts at extra cost) and 5 evaluation boards.

**The harness does most of the hard part for us.** ChipIgnite submissions
build on **Caravel**, a pre-designed, silicon-proven harness chip: it
already contains the full IO pad ring (sky130_fd_io cells, ESD clamps,
6 power domains: vddio/vdda/vccd/vssio/vssa/vssd), a management RISC-V
core (PicoRV32-based), clocking/POR/housekeeping SPI, and a Wishbone
bus. We do NOT design pads, chip-level power distribution, or ESD
ourselves -- that's Caravel's job, already done. What we DO still have
to do:
- Write a `user_project_wrapper` module (fixed name, fixed port list --
  the template Caravel requires) instantiating our actual design
  (core + dmem_sram, eventually more). This is pure integration work:
  deciding how our UART/GPIO needs map onto the 38 user-configurable
  GPIO pins Caravel exposes, and/or using the Wishbone port for
  memory-mapped access instead of dedicating pins to everything.
  Direct tie-in to CLAUDE.md's existing Stage 3 (bare-metal C, UART,
  memory-mapped I/O) -- this isn't new scope, it's the same milestone
  with a real hardware target instead of just FPGA.
- Run our OWN floorplan/PDN/P&R for just that wrapper's area -- same
  skill already proven on dmem_sram (FP_PDN_MACRO_HOOKS, macro
  placement, antenna/DRC/LVS signoff), just scoped to a bigger slice.
  Submit only that hardened GDS; efabless splices it into a complete
  Caravel chip automatically -- we never touch the full-chip GDS
  ourselves.
- User project area is ~2.8mm x 2.8mm (~8mm^2, sources vary slightly
  by harness version) -- comfortably larger than dmem_sram's 1.3mm^2
  die, real room left for the actual core logic (which, per the FPGA
  LUT estimates in CLAUDE.md, is tiny compared to the SRAM macros
  anyway).

**What comes back**: packaged chips (64-pin QFN, solderable, not bare
die) and evaluation boards -- typically ~100 QFN parts + 5 eval boards
per the ChipIgnite terms above. Years of prior Caravel-based shuttle
runs already produced an open-source, community-standard test board
(an M.2-connector daughterboard plugging into a motherboard) -- initial
bring-up likely does NOT require designing our own PCB from scratch.

**Real bring-up sequence** (documented from prior Caravel projects'
actual process, not invented here):
1. Power-on sanity: rails don't short, status LED blinks as expected,
   oscilloscope check on GPIO pins.
2. Alive check: read a known chip-ID register back over the
   housekeeping SPI -- confirms the die responds at all, before
   touching our own logic.
3. Functional test: **our existing testbench suite becomes the actual
   silicon test plan** -- load the same programs already verified in
   Verilator (riscv-tests-style programs, sum_array, loadstore tests)
   onto real silicon via UART/Wishbone, compare against the golden
   values already proven in simulation. This is the main reason a
   rigorous testbench suite built during RTL development pays off
   again at silicon bring-up, not just in sim.
4. Characterization: sweep clock frequency for the real max Fmax,
   compare against STA's prediction -- the step that actually
   validates (or corrects) docs/metrics.md against real hardware
   instead of just tool estimates.

**PCB responsibility**: not required for initial bring-up (reuse the
community Caravel board). Required later, on us, if/when we want a
dedicated board around just our chip instead of generic Caravel
infrastructure -- a legitimate, separable, later task (KiCad is the
standard free tool), not a blocker.

**Still open, deliberately not decided yet**: whether to actually
commit to this path now, and exactly what goes into the
user_project_wrapper for a first submission (core + dmem_sram alone?
core + dmem_sram + imem equivalent + minimal UART?). Resolving the
remaining 2 antenna violations on dmem_sram (see 2026-10-14 entry)
is still open too, and would need resolving before any real submission
regardless of final scope.

## 2026-10-17 — Final plan: SRAM macro rebuild (Track A) + LUI/AUIPC + riscv-arch-test smoke test (Track B)

Two independent tracks, agreed after exploring both the ASIC memory
macro choice and what running riscv-arch-test actually requires. Not
yet started -- this is the plan, captured before implementation.

**Why two independent tracks, not one sequential list**: Track A
(SRAM macro selection) only affects the real ASIC/OpenLane flow --
it's invisible to Verilator simulation, where imem.sv/dmem.sv are
plain register arrays regardless of which real macro would back them
in silicon. Track B (closing the LUI/AUIPC gap, running
riscv-arch-test) needs none of Track A's output. Doing A first (per
explicit preference) is fine; if A stalls, B isn't blocked.

### Track A -- proper imem/dmem rebuild on the right SRAM macro

Motivation: dmem_sram.sv today uses 4 instances of an 8-bit-wide
macro (sky130_sram_1kbyte_1rw1r_8x1024_8) to fake 32-bit-word access --
needed because that was the macro we happened to find first. The same
PDK bundle also has sky130_sram_2kbyte_1rw1r_32x512_8, natively 32-bit
wide: two of those (one for imem, one for dmem) measure smaller
(0.569mm^2 vs 0.813mm^2 for dmem alone today) AND cover imem too
(which has no real macro at all right now) AND use roughly half the
leakage power (0.0177 vs 4x0.0095=0.038) AND need none of the
lane-splitting wrapper logic, since the 2KB macro's wmask0 is natively
4 bits (one per byte) -- the macro handles byte/halfword writes
itself. Settled on the SHAPE (one macro per memory, no lane-splitting)
but not yet the final SIZE -- 1KB/32x256 matches today's actual 1KB
need with 2x headroom, but whether a SINGLE-PORT ("1rw", not "1rw1r")
variant exists at that size is still open; we don't use the second
read port in this design (imem/dmem stay separate, no port-sharing),
so a single-port macro would likely be smaller still for the same
capacity. Steps:

1. Survey the full macro catalog -- not just the 4 variants in our
   locally-installed PDK copy, but the broader set seen in the
   shuttle repo (1KB/2KB/4KB/8KB, each in 1rw1r and 1rw-only flavors).
   Build a resource table: name, width x depth, total capacity, port
   config, physical area, leakage power, units-verified or not. (We
   already know 4KB/8KB shuttle-sourced LEFs may carry the same
   2000-vs-1000 database-micron units bug the 1KB one originally had
   -- re-verify per macro, don't assume.)
2. Specifically resolve the single-port question above before
   finalizing a size/shape pick.
3. Build imem_sram.sv (new) and a rebuilt, simplified dmem_sram.sv
   using the chosen macro -- one instance each, no lane_sel/din0
   per-lane routing, relying on the macro's own multi-bit wmask0 for
   byte/halfword stores.
4. Dedicated testbenches for each (tb_imem_sram.sv, new
   tb_dmem_sram.sv) against the real macro model, following the
   existing tb_dmem_sram.sv pattern -- verify functional equivalence
   to the generic imem.sv/dmem.sv (word/byte/halfword read/write,
   neighbor-safety, alignment) before trusting either. This is the
   same discipline that caught two real bugs (wrong din0 routing, a
   testbench timing assumption) the first time around -- "equivalent
   to the generic version" is established by deliberately testing the
   macro-backed version separately, not assumed.
5. Core-level integration test with BOTH imem_sram and dmem_sram wired
   in together (extends the tb_core_loadstore_sram.sv pattern, which
   only exercised dmem_sram).
6. Re-run the full OpenLane ASIC flow with the new macros. Confirm the
   expected area/power improvement actually materializes, and that
   timing/DRC/LVS/antenna results stay clean (or improve) -- don't
   assume the numbers above transfer perfectly to a real P&R run.
7. Document real findings (not projected ones) here.

### Track B -- close the LUI/AUIPC gap, smoke-test riscv-arch-test

Motivation: tried to scope riscv-arch-test's "I" (base integer,
unprivileged) suite as a lighter-weight alternative to riscv-tests
(which needs Zicsr + trap handling we don't have at all). Confirmed
via PicoRV32's own existing port that the unprivileged suite doesn't
need CSRs/traps -- but found a real, confirmed blocker anyway: every
single generated test file's shared entry macro (RVTEST_BEGIN) does
`LA(ra, rvmodel_boot); jalr ra` before any real test logic runs, and
LA expands to LUI+ADDI (or AUIPC+ADDI) -- neither of which exists in
decoder.sv (confirmed via grep, not assumed). This is a real,
pre-existing RV32I base-ISA gap this exercise surfaced, not a
riscv-arch-test-specific problem -- real compiled C already needed
AUIPC (dot_product.c) and LUI (global_array.c) earlier, we just never
ran either program, only inspected their disassembly.

1. Implement LUI + AUIPC in decoder.sv/core.sv. Verify against the
   existing full regression plus new targeted tests.
2. Write our own rvmodel_macros.h -- our own RVMODEL_BOOT/HALT_PASS/
   HALT_FAIL convention (e.g. magic-address write + infinite loop,
   watched by our testbench -- same spirit as PicoRV32's own port,
   which does exactly this since it also has no CSRs/traps).
3. Write a Harvard-aware link.ld: TWO memory regions (imem, dmem),
   sized to our CURRENT 1KB/1KB depths (not whatever Track A ends up
   with -- these are independent), each legitimately based at 0x0
   (true Harvard, no shared address map, unlike the standard
   single-`ram`-region template this needs to replace). Include
   explicit per-region size-overflow assertions, mirroring PicoRV32's
   own link.ld pattern.
4. Write the testbench: load a compiled riscv-arch-test program, run
   it, watch for our halt signal, read back the signature region.
5. Attempt I-add-00.S as the first real test. Expect at least one more
   gap to surface (RVTEST_SIGUPD's actual instruction needs haven't
   been verified yet, only its call sites seen) -- plan to iterate,
   not expect it to run clean on the first try.
6. Once one test passes cleanly, expand to the rest of the rv32i/I
   suite.
7. Separately, later, explicitly NOT bundled into this pass: decide
   whether to pursue true compliance (comparing against a golden
   signature from the SAIL formal reference model, which we don't
   have set up) versus treating "runs to completion with a sane
   signature" as sufficient for now. Passing riscv-arch-test, once
   reachable, proves ISA-semantic correctness for the base integer
   ISA -- not timing, not physical signoff, not anything outside base
   RV32I, and not "production quality" on its own; it's one layer in
   the verification pyramid this project's already building
   (hand-tests -> ISA compliance -> real GCC output -> FPGA -> ASIC
   signoff -> silicon bring-up).

## 2026-10-17 — imem_sram scoped out of Track A; pipelining is the real fix, not a workaround

While building the single-port SRAM macro wrapper (see the macro
survey entry above), found that imem.sv's fetch path is purely
combinational (`assign instr_o = mem[...]`, no clock at all) --
unlike dmem.sv, which we already made synchronous. Every real SRAM
macro is inherently registered (same one-cycle latency dmem_sram
already has), so wrapping one for imem would require stalling EVERY
instruction fetch, not just loads -- roughly halving the core's
throughput, a real regression against the project's own tracked
CoreMark/MHz target, and a change touching cycle-count assertions in
nearly every existing testbench.

**This is the same gap already flagged (2026-10-13 entry) as
"imem.sv's own combinational-read limitation... explicitly left for
later."** We're now at that later, and the right fix isn't a stall --
it's the 5-stage pipeline already on CLAUDE.md's own roadmap
("Realistic near-term target: 1.0-1.5 CoreMark/MHz with a basic
5-stage pipeline"). A stall wastes a cycle doing nothing useful while
waiting on registered memory; a real pipeline stage register doesn't
wait at all -- a different instruction occupies that cycle, one stage
behind, so throughput stays at 1 instruction/cycle even though any
single instruction's latency through fetch is still a cycle. The
SRAM macro's own registered output *is* the pipeline register a real
fetch stage needs anyway -- using real SRAM for imem stops costing
anything extra once the core is actually pipelined.

Not a small addition, though: pipelining's real cost isn't the
register itself, it's hazard handling -- data hazards (forwarding,
e.g. ADD x1,x2,x3 immediately followed by ADD x4,x1,x5) and control
hazards (branches resolving after instructions behind them have
already been fetched). regfile.sv already has a BYPASS_EN parameter
with a comment anticipating exactly this ("no pipeline overlap, so no
hazard to forward around here") -- half-designed already, dormant
until the pipeline exists to use it.

**Decision**: scope imem_sram out of the current optimization pass.
dmem_sram gets the real-SRAM-macro rebuild now (dmem.sv is already
synchronous, no fetch-stall problem to solve); imem_sram waits for
the pipeline redesign, at which point it stops being a special case
at all.

## 2026-10-17 — dmem_sram real ASIC re-run: antenna and LVS now fully PASS

Re-ran the full OpenLane flow against the rebuilt single-macro
dmem_sram.sv (sky130_sram_1kbyte_1rw1r_32x256_8). One real new issue
hit and fixed, then a genuinely clean result -- the best of the three
real runs this module has now been through.

**New issue, fixed**: OpenROAD.RepairDesignPostGPL failed on
`[RSZ-0090] Max transition time from SDC is 0.040ns. Best achievable
transition time is 0.043ns` -- a 0.003ns overage, from the macro's own
wide (32-bit) output bus against the PDK's conservative default
max-transition constraint (MAX_TRANSITION_CONSTRAINT, clamped to the
PDK's DEFAULT_MAX_TRAN since our 25ns clock period's 10% would
otherwise be used). Fixed by explicitly setting
"MAX_TRANSITION_CONSTRAINT": 0.1 in config.json -- a standard,
well-understood override for macro-heavy designs with known wide
output buses, not a workaround for a real defect (confirmed: even a
full resynthesis attempt could only reach 0.043ns, 7.5% over the
default, not a sign of a fundamentally broken net).

**Result, compared across all three real runs this module has had:**

| Run | Floorplan | Antenna | LVS | Magic DRC | KLayout DRC | Timing |
|---|---|---|---|---|---|---|
| 2026-10-13 | 4 lanes, 1x4 row | 9 pin/6 net | 5 errors* | 11.3M | 0 | clean |
| 2026-10-14 | 4 lanes, 2x2 grid | 2 pin/2 net | 5 errors* | 11.3M | 0 | clean |
| 2026-10-17 | 1 macro | **0 (PASS)** | **PASS** | 2.8M | 0 | clean |

(*both 4-lane LVS runs: 0 unmatched pins, exact device-class
equivalence -- traced to fill/decap/tap cell power-pin counting, not a
real connectivity bug, as already documented. The single-macro run's
clean LVS removes even that residual ambiguity.)

Antenna going fully to zero (not just improved) confirms the
macro-to-logic-distance hypothesis completely: with only one macro,
there's nothing far away to route to in the first place. Magic DRC's
error count dropped roughly in proportion to the macro's own smaller
internal geometry (one ~0.191mm^2 macro vs four ~0.203mm^2 ones) --
consistent with it being the same macro-internal-geometry false
positive as before, just less of it, not a different phenomenon.

**Final die: 650x600um (0.39mm^2), down from 1150x1120um (1.288mm^2)
for the 2x2-grid 4-lane version** -- a real ~70% reduction in the
module's overall footprint, not just the macro's own area, once the
die no longer needs room for 4 macros and their surrounding
routing/PDN margin. 53.1% final utilization, zero setup/hold/slew/cap
violations, zero clock skew. Complete final/ output produced (GDS,
LEF, LIB, SPEF, SDF, netlists) -- the first of this module's runs to
reach genuinely full signoff output, not just a signoff-metrics
report.

**Status**: dmem_sram is now, by every real signoff metric gathered
across three actual runs, in its best state yet -- smaller, lower
power (per the macro survey), antenna-clean, LVS-clean, timing-clean.
The only remaining non-clean item (Magic DRC's macro-internal false
positive) is well understood, corroborated independently by KLayout,
and not considered blocking for this component. imem_sram remains
deliberately out of scope pending the pipeline redesign (see the
2026-10-17 imem_sram-scoping entry above).

## 2026-10-17 — ACT4 toolchain adopted; our own DUT config builds real self-checking ELFs

Track B, steps 2-ish through the self-checking-ELF milestone. Adopted
the real riscv-arch-test ACT4 framework (not a hand-rolled signature-
dump shortcut -- see the discussion earlier this session on why: ACT4
bakes Sail-computed golden answers into each ELF, giving a real
pass/fail verdict for free, instead of leaving us to separately stand
up Sail ourselves later anyway).

**Toolchain installed**: mise (manages uv/Ruby/Bundler for the UDB
gem), the RISC-V Sail reference model (release 0.16, prebuilt binary),
and a prebuilt riscv32-unknown-elf GCC 16.1.0 toolchain (the project's
existing system riscv64-unknown-elf-gcc is only 13.2.0; ACT4 hard-
requires GCC 15+ -- a real version-check failure caught before
chasing it as something else). Sanity-checked the whole chain first
against the existing PicoRV32 example config (385 ELFs, all succeeded)
before writing anything of our own, to separate "is the tooling itself
working" from "is our own config correct."

**Our own DUT config** (riscv-arch-test-config/): a UDB architecture
file, rvmodel_macros.h, link.ld, sail.json, and test_config.yaml,
modeled on PicoRV32's own config (also CSR-less, unprivileged-only)
but NOT a copy -- real, deliberate differences from PicoRV32 captured
with reasoning, not just values changed:
- No M/C/Zmmul/Zca -- this core has none of them.
- TRAP_ON_* all false: unlike PicoRV32 (which traps via CATCH_ILLINSN
  on illegal/unimplemented/reserved encodings), decoder.sv's default
  case is a silent no-op, not a trap.
- MISALIGNED_LDST true (and the two new parameters UDB requires once
  that's true -- MISALIGNED_MAX_ATOMICITY_GRANULE_SIZE=4,
  MISALIGNED_SPLIT_STRATEGY=sequential_bytes, plus flipping
  MISALIGNED_LDST_EXCEPTION_PRIORITY from PicoRV32's "high" to the
  UDB-enforced "low" once granule size > 1): unlike PicoRV32 (which
  catches misalignment via CATCH_MISALIGN), dmem.sv has no alignment
  check at all -- any byte address works correctly.
- RVMODEL_HALT_PASS/FAIL: this core has no ebreak/trap mechanism of
  any kind, so termination is a pure memory-write convention (a magic
  word to a reserved address) instead of PicoRV32's own similar
  but differently-addressed approach.

**Real, non-obvious problem found and fixed**: giving imem and dmem
both DMEM_ORIGIN=IMEM_ORIGIN=0x0 in link.ld (matching how our actual
Harvard hardware has no issue with this, since fetch/data access are
physically separate ports) breaks Sail, which uses one flat, unified
address space with no notion of our two separate ports -- it would see
code and data as *overlapping*, corrupting the golden-value
computation. Fixed by giving dmem a nonzero, non-overlapping base
address purely for Sail's benefit; real hardware is unaffected either
way since dmem.sv already truncates to its own low address bits
regardless of the nominal linked address.

**Second real problem, iteratively discovered across several build
attempts**: the self-checking ELFs this framework generates are much
bigger than dmem.sv/imem.sv's real 1024-byte depths -- one test's
signature data alone (I-add-00, SIGUPD_COUNT=402) overflowed a
32KB dmem budget by 5624 bytes, and I-jal-00's compiled code needed
over 128KB of imem. Both regions ended up generously oversized (imem
256KB, dmem 64KB) through repeated measure-and-enlarge iterations
rather than a single calculation, since different instructions'
tests vary a lot in both code and signature size. This is legitimate
compliance-testing infrastructure sizing, not a hardware target --
same reasoning as using a real SRAM macro for dmem_sram.sv being a
separate, ASIC-specific concern from what plain simulation needs.
core.sv will need new IMEM_DEPTH_BYTES/DMEM_DEPTH_BYTES-style
parameters (not yet added) so this testbench can override depth
without touching the 1024-byte default every other testbench relies
on.

**Result**: `make` against our own config exits 0, producing 44 real
self-checking ELFs under rv32i/I (including I-add-00.elf), each with
Sail-computed golden signatures baked in.

**Not yet done**: core.sv doesn't yet expose depth-override parameters
for imem/dmem (needed before any of these ELFs can actually run in
Verilator against a correctly-sized memory) -- and no testbench exists
yet to load an ELF's segments, run it, watch RVMODEL_HALT_ADDR for the
halt signal, and report the result. That's the next concrete step.

## 2026-10-17 — First real riscv-arch-test PASS: I-add-00, Sail-verified

Closed Track B's whole arc: core.sv gained IMEM_DEPTH_WORDS/
DMEM_DEPTH_BYTES override parameters (defaults unchanged at 256
words/1024 bytes -- every existing testbench relies on that and is
unaffected), a new elf_to_hex.py converts a riscv-arch-test ELF's
imem/dmem segments into $readmemh-compatible hex (objcopy -O binary
per-section, then packed into 32-bit words for imem / plain bytes for
dmem -- scoped to this project's specific link.ld layout, not a
generic ELF loader), and tb_riscv_arch_test_I_add.sv loads I-add-00's
real compiled+signed ELF, runs it, and watches dmem for the
RVMODEL_HALT_PASS/FAIL magic word (dmem.sv's own address truncation
means the linked halt address 0x8FFF8 lands at array index 0xFFF8,
confirmed and used directly rather than assumed).

**Result: PASS, after 4577 cycles.** This is a materially different
kind of evidence than anything else in this project's test suite —
every other testbench's "expected" value was something we wrote by
hand; I-add-00's golden signature was computed by the actual RISC-V
Sail reference model, independent of our own understanding of what
ADD should do. A pass here means our core's ADD instruction, plus
everything the test's own entry/exit sequence depends on (AUIPC for
the LA-based boot jump, SW/BEQ/JAL for RVTEST_SIGUPD's signature
recording, our own memory-write halt convention), all agree with the
official architecture -- not just with each other.

Full existing regression (all 12 other testbenches) still passes
unchanged.

**What this does and doesn't prove, stated plainly**: this confirms
ADD's instruction-level semantics match the RISC-V spec, exhaustively
across the test's ~400 generated cases (operand corners, register
combinations) -- genuinely more thorough than the hand-written ALU/
decoder tests already in this suite. It says nothing about the other
36 rv32i/I test files (not run yet), nothing about timing/physical
signoff, and nothing about this core's eventual GEMM-accelerator
extensions or system-level behavior. One real compliance data point,
not a certification -- the next, cheap step is running the rest of
the generated rv32i/I suite (all 44 ELFs already exist) through the
same loader/testbench pattern.

**Known rough edges, not yet cleaned up**: tb_riscv_arch_test_I_add.sv
is hardcoded to I-add-00 specifically (file paths, not yet
parameterized to take any ELF as an argument) -- generalizing it to
loop over all 44 generated ELFs is the natural next step before this
becomes a real part of the regular regression. elf_to_hex.py's
word-packing also doesn't handle a nonempty .bss region (I-add-00's
happens to be empty) -- would need explicit zero-padding logic for
tests where .bss actually holds something.

## 2026-10-17 — Full riscv-arch-test rv32i/I + Misalign sweep: 44/44 PASS

Generalized tb_riscv_arch_test_I_add.sv into tb_riscv_arch_test.sv:
takes IMEM_HEX/DMEM_HEX/TEST_NAME as runtime plusargs (`$value$plusargs`)
instead of compile-time parameters, loading both memories via a
hierarchically-poked $readmemh after a `#0` delay (letting imem.sv's
own elaboration-time load happen first, then immediately overwriting
it with the real test's content) -- one compiled Verilator binary now
sweeps every generated ELF without recompiling per test.
run_arch_test_sweep.sh drives this: for each ELF, calls elf_to_hex.py,
runs the binary with the right plusargs, and tabulates PASS/FAIL/
TIMEOUT. Generated per-test hex files live in sim/progs/arch_test_sweep/
(gitignored -- regeneratable from the ELFs, unlike the one committed
I-add-00 pair kept as a concrete worked example).

**Result: 44/44 PASS** -- every generated rv32i/I test (add through
xori, 38 files) plus every rv32i/Misalign test (lh/lhu/lw/sh/sw, 5
files auto-selected by the UDB config's MISALIGNED_LDST: true
declaration). Two results specifically worth calling out, since they
were flagged as open questions rather than assumed before running:

- **I-fence-00 PASS**: decoder.sv has never implemented FENCE (opcode
  MISC-MEM falls into the default no-op case) -- this confirms a
  no-op is architecturally indistinguishable from a real fence for a
  core with no reordering or caching to fence against, not just that
  nothing crashes.
- **All 5 Misalign-* tests PASS**: dmem.sv has no special-case logic
  for misaligned multi-byte access at all -- it's a flat byte array,
  and any address just indexes into it directly. This was the one
  area of real, if modest, uncertainty (more complex addressing logic
  than the aligned case, never specifically stress-tested by hand),
  and it holds up.

Per-test cycle/instruction data (via the retired/loads instrumentation
added earlier) also makes a load-heavy-vs-branch-heavy instruction mix
difference visible directly: I-jal-00 is the extreme outlier at 16372
cycles/16260 retired (JAL's own test file is far larger than any
other instruction's -- consistent with the 128KB+ imem overflow hit
while sizing link.ld earlier), while I-nop-00 is the cheapest real
run at 217 cycles for 215 instructions (CPI~1.01, almost no loads --
the cleanest case of this core's true single-cycle behavior with
nothing to stall on).

This closes riscv-arch-test's half of CLAUDE.md's Correctness Gate
("riscv-tests: PASS, riscv-arch-test: PASS") for the rv32i/I
extension specifically -- riscv-tests itself (a separate, older
suite) hasn't been run yet, and this covers only the I extension's
own test files, not any future extension this core might gain.

Full existing regression (12 other testbenches) unaffected.

## 2026-10-17 — fpga_top.sv: a full-core LUT number isn't available yet, and why

Built rtl/fpga_top.sv (Makefile TOP=fpga_top) to give core.sv -- whose
only ports are clk_i/rst_ni -- some synthesis-visible effect, since
standalone it collapses to 2 IBUF cells and nothing else (2026-10-03
entry). core.sv itself stays untouched; fpga_top.sv instantiates it
and exposes a heartbeat + PC bits to 4 LEDs. First attempt tried
hierarchical dot-access to core's internal signals (u_core.pc, etc.)
from fpga_top -- Yosys's SV frontend doesn't reliably support this for
synthesis the way Verilator does for simulation: it silently resolved
`u_core.pc` to a 1-bit implicit wire and set an out-of-range slice to
undef, rather than erroring. Fix: added two small, purely-additive
debug output ports to core.sv (retired_o, pc_o) exposing signals it
already computes -- no existing port changed, every existing testbench
unaffected (confirmed by re-running the full regression + the 44-test
riscv-arch-test sweep).

**First synthesis attempt (basic_test.hex, 4 real instructions, rest
implicitly zero): 38 LUTs, 36 FFs.** Collapsed, not minimal -- "Number
of memories: 0" in the synth log means imem's 256-deep array never
mapped to real BRAM; since its $readmemh content is a synthesis-time
constant and almost all of it is trivially zero, Yosys correctly
proved every branch/jump/load/store/LUI/AUIPC decode path unreachable
for this specific tiny program and deleted them.

**Second attempt (diverse_opcodes.hex, built via the installed
riscv32-unknown-elf toolchain from a hand-written assembly source
exercising every RV32I instruction type once with non-constant
operands): 48,588 LUTs.** The opposite failure mode, equally
unusable: with genuinely incompressible content in all 256 entries,
Yosys has no choice but to synthesize imem's address decode as a
literal 256-way 32-bit combinational mux built from raw LUTs --
something no real design would ever do with a block RAM available.
dmem's ~8800 FF count in this run is legitimate (matches its known
1024-byte flip-flop-array design); the LUT explosion is specifically
imem's ROM-as-LUTs artifact.

**Root cause, not a flow misconfiguration**: imem.sv's read is purely
combinational (asynchronous). Xilinx BRAM primitives are
synchronous-read-only, so there was never a chance of BRAM inference
succeeding regardless of program content -- the two failed attempts
bracket the same underlying gap from opposite directions (too-trivial
content under-counts by deleting real logic; too-diverse content
over-counts by forcing a ROM-as-LUTs expansion), confirming there's no
usable middle-ground program to pick. A meaningful full-core LUT
number needs imem's read to actually be registered first. That's not
a quick fix on its own either -- see the next entry.

docs/metrics.md's LUT/FF fields stay explicitly TBD rather than
publish either number.

## 2026-10-17 — Pipelining: scoping and Stage 1 (pipeline registers, no hazards)

Registering imem's read (the fix the entry above needs) isn't free on
its own: it adds one cycle of latency between presenting an address
and getting the instruction back, exactly like dmem already has for
loads. Without anything else changing, every instruction -- not just
loads -- would need a stall-and-retry cycle, roughly doubling cycle
count across the board. The only way to register the read without
that regression is a real pipeline: fetch instruction N+1 while
instruction N is still finishing decode/execute/writeback, hiding the
latency behind other instructions' work instead of paying a dedicated
stall. This is also just the next item on CLAUDE.md's own roadmap
("basic 5-stage pipeline"), not a detour invented to solve the LUT
problem -- every reference core in CLAUDE.md's own ladder shows the
same thing directly: PicoRV32 (no pipeline) sits at ~0.9 CoreMark/MHz;
VexRiscv (pipelined) reaches 1.4-3.9.

**Agreed build order** (staged, matching this project's practice of
proving one piece before adding the next):
1. Pipeline registers only, no hazard handling -- verify against a
   hazard-free program (enough independent instructions between any
   dependent pair; no branches/jumps at all, since redirect isn't
   wired yet).
2. Stall-only hazard handling (data, load-use, always-flush-on-
   branch) -- correct but slow. Full regression + the 44-test
   riscv-arch-test sweep should all still PASS, with worse cycle
   counts than the single-cycle core.
3. Forwarding + early branch resolution -- CPI should improve past
   single-cycle here, and CLAUDE.md's 1.0-1.5 CoreMark/MHz target
   becomes reachable.
4. Re-measure everything: CoreMark/MHz, the full riscv-arch-test
   sweep's cycle counts, and (closing the loop from the entry above) a
   real FPGA LUT/FF number, since imem's registered read is now a
   natural, free part of IF/ID.

**Stage 1, done**: rtl/core_pipelined.sv, a new module alongside the
existing rtl/core.sv (not a replacement -- every existing testbench
keeps targeting the single-cycle core, completely unaffected). Real
IF/ID/EX/MEM/WB staging with a pipeline register at each boundary.
Key design decision: dmem.sv's (and the new rtl/imem_pipelined.sv's)
own internal registered-read ARE the EX/MEM and IF/ID boundary's
memory-specific latch -- each is driven directly from the producing
stage's combinational output, not through an extra register -- so
their existing one-cycle registered-read timing lines up exactly with
the next stage's needs, with zero added latency. A separate explicit
pipeline register at each boundary carries everything else (control
flags, rd, pc-derived values for JAL/JALR/AUIPC/LUI) across, mirroring
core.sv's own existing wdata_i writeback mux almost exactly, just with
each term now arriving via a register instead of being available
same-cycle.

Deliberately NOT done yet, consistent with "pipeline registers only"
being the whole point of this stage: no PC redirect on branch/jump
(pc_next is unconditionally pc+4; branch_taken/jump targets are fully
computed in EX but unused -- wiring redirect without the matching
flush logic would be worse than not wiring it, since it'd silently
execute wrong-path instructions instead of just lacking the feature
yet), no data-hazard stall or forwarding (BYPASS_EN=0, same as
core.sv), no load-use stall.

**Verification**: sim/progs/pipeline_stage1_test.hex (from a new
hand-written assembly source, assembled via the installed
riscv32-unknown-elf toolchain -- not hand-encoded, to avoid opcode
mistakes), 42 instructions exercising every RV32I instruction type,
built specifically to be hazard-free: at least 10 independent
instructions between any register write and its later read (well past
this no-forwarding pipeline's 4-instruction minimum safe spacing --
instruction k entries after a write has its own register-read at
cycle pc_write+k+1, which only needs k>=4 to land strictly after the
write's WB at pc_write+4), and no branches/jumps at all. Every
expected value hand-traced and confirmed correct on the first real
run: sim/tb_core_pipelined_stage1.sv, all checks PASS.

**One real bug found and fixed along the way, unrelated to the
pipeline logic itself**: used `always_ff @(posedge clk_i or negedge
rst_ni)` (asynchronous reset) for the new pipeline registers, while
d_ff.sv (and everything built on it so far) uses synchronous reset
(`always_ff @(posedge clk_i) if (!rst_ni) ...`). Verilator's
SYNCASYNCNET warning caught the inconsistency; fixed by matching the
existing synchronous-reset convention everywhere in
core_pipelined.sv, not by suppressing the warning.

**One real regression found and fixed, from the EARLIER debug-port
addition to core.sv, not from this stage's own work**: adding
retired_o/pc_o to core.sv's port list (previous entry) broke every
OTHER existing testbench's build -- Verilator's -Wall flags an
unconnected output port (PINMISSING) as a hard error by default, and
none of the 6 testbenches instantiating plain core.sv connect the two
new debug ports they have no reason to care about. This was a real
process gap: the regression was declared clean right after that edit
without actually re-running it. Fixed with a targeted
`-Wno-PINMISSING` in sim/Makefile and run_arch_test_sweep.sh (same
spirit as the existing `-Wno-DECLFILENAME`) rather than editing six
testbenches to wire up ports they don't use. Full regression (12
testbenches + the new stage-1 test) and the 44-test riscv-arch-test
sweep all reconfirmed passing after the fix.

## 2026-10-17 — Pipelining Stage 2: stall-only hazard handling, two real bugs found

Added data-hazard stalling, load-use handling (folded into the same
uniform rule -- see below), and always-flush-on-redirect control-hazard
handling directly to rtl/core_pipelined.sv (not a new module -- stage 1's
plain staging is the base this builds on, and stage 1's own testbench/
program still pass completely unchanged against the now-enhanced module,
confirming the additions don't disturb the hazard-free case).

**Data hazards, including load-use**: stall_data_hazard compares ID's
rs1/rs2 against the destination register of every instruction still in
flight (EX, MEM, or WB -- anything that hasn't actually written the
regfile yet) and holds the ID-stage instruction in place, bubbling EX,
until the producer drains past WB. Confirmed directly from regfile.sv's
read assignment (plain `reg_out[raddr]`, no same-cycle forwarding term,
since BYPASS_EN=0 here) that a WB-stage write during cycle T only
becomes visible to a read starting cycle T+1 -- this is what fixes the
stall's exact length, not a guess. Deliberately no separate "load-use"
case: with zero forwarding anywhere yet, a load and a plain ALU result
become visible to the regfile at the identical relative cycle (5 stages
after their own IF), so the same uniform rule already covers both --
load-use only becomes a distinct, special case once forwarding exists
(stage 3), since forwarding can resolve an ALU-result dependency
immediately but a load's value genuinely isn't ready until MEM
finishes, one cycle later.

**Control hazards**: all branches/jumps resolve in EX (reusing the ALU,
same as before) and always flush on redirect -- correctness over
speed, deferring early resolution to stage 3. Since resolution happens
2 stages after IF, two wrong-path instructions are already in flight
when a redirect is decided: whatever's in ID that cycle (flush) and
whatever was in IF the cycle before, now entering ID (flush_d, a one-
cycle-delayed copy of flush).

**Two real, found-not-assumed bugs, both the same root shape**: PC
freezing during a stall doesn't automatically freeze everything that
depends on the frozen PC, because the freeze is detected one cycle
"too late" relative to IF's own progress (fetch always runs one stage
ahead of the hazard check that triggers a stall).

1. imem_pipelined's own internal register updates unconditionally
   every cycle. Freezing `pc` during a stall just means the SAME
   address gets presented again -- but the instruction that was
   *already* fetched into IF the cycle the stall was first detected
   (using the pre-stall, already-advanced PC) still overwrites the
   stalled instruction sitting in ID one cycle later. Found via a
   cycle-by-cycle $display trace after a hand-derived timing argument
   said the design should already work and the first real run
   (tb_core_pipelined_stage2.sv) showed every single hazard-dependent
   result silently staying at its reset value of 0 -- the stalled
   instruction was being skipped entirely, not delayed. Fixed by
   giving imem_pipelined.sv a `hold_i` input (driven by
   stall_data_hazard) that suppresses its internal update instead of
   letting it re-latch every cycle regardless.
2. pc_id (the explicit PC-tracking register paired with instr_id) had
   the identical gap: it was captured unconditionally (`pc_id <= pc`
   every cycle), which seemed safe since `pc` itself stays constant
   during a stall -- but by the time a stall is first detected, `pc`
   has *already* advanced past the stalled instruction's own address
   (same one-cycle lag as bug 1). pc_id would race ahead to that
   already-fetched next instruction's address while instr_id correctly
   stayed frozen, desynchronizing the two. Silent for pure ALU/load
   hazards (which don't use pc_id), but corrupted branch-target and
   JAL/JALR return-address arithmetic for the specific case of a
   branch/jump that ALSO has a data hazard of its own (e.g. `beq`
   depending on a register written one instruction earlier) --
   exactly two of the test program's cases hit this and failed
   (a taken branch landing 4 bytes past its real target, skipping the
   correct post-branch instruction entirely; a JALR return address off
   by one instruction). Fixed by gating pc_id's update with the same
   stall_data_hazard condition as imem_pipelined's hold_i.

**Verification**: sim/progs/pipeline_stage2_test.hex (pipeline_stage2.S,
assembled via the real toolchain), specifically built to exercise what
stage 1 avoided -- back-to-back dependent instructions (1 and 2
instructions apart), a load consumed by the very next instruction, a
not-taken branch, a taken branch, and a JAL and a JALR each landing on
a dependent instruction. All checks pass after the two fixes above
(sim/tb_core_pipelined_stage2.sv). Full regression (12 existing
testbenches + stage 1's own test) and the 44-test riscv-arch-test
sweep (which targets the untouched single-cycle core.sv, not touched
this round) all reconfirmed passing.

**Expected, not yet measured**: this stage trades correctness for
speed on purpose -- cycle counts on anything with real dependencies or
branches should be measurably worse than the single-cycle core.sv,
not better. Stage 3 (forwarding + early branch resolution) is what's
supposed to recover and, per CLAUDE.md's reference ladder, ideally
surpass it.

## 2026-10-17 — Pipelining Stage 3a: forwarding replaces all data-hazard stalls

Replaced stage 2's stall_data_hazard (and the hold_i/pc_id-freeze
machinery it needed) entirely with forwarding: EX/MEM and MEM/WB
register values route directly into the ALU's a_i/b_i inputs (and into
a store's wdata_i -- found this needed fixing too, since rdata2_ex
feeds dmem directly and a store's value-to-write needs forwarding
exactly like any other register use). fwd_value_mem mirrors the
WB-stage wdata_wb mux one stage earlier, so forwarding gives whichever
value (alu_result/load_data/pc_plus_4/imm/pc_plus_imm) is actually an
instruction's real result, not just alu_result_mem -- forwarding a
load or a JAL/JALR/LUI/AUIPC result needed this, a plain ALU op
wouldn't have exposed the gap. EX/MEM forwarding takes priority over
MEM/WB when both match (the closer producer is the more recent one in
program order).

**Genuinely surprising result, specific to this core's own memory
design rather than a general pipelining fact**: no separate load-use
stall is needed either, even though every reference on 5-stage RISC-V
pipelines says it's unavoidable even with forwarding. The usual reason
load-use needs its own stall is that a typical pipeline's MEM stage
performs the memory access itself, so the loaded value isn't
available until a further register (MEM/WB) latches it. Here,
dmem.sv's read was already registered before any of this pipelining
work started (its address is presented during the producer's EX
stage, matching how the real sky130 SRAM macro behaves -- see the
2026-10-13 entry), so the data is already valid starting the very
first cycle of MEM, nothing further to wait for. A consumer one
instruction behind a load is in EX exactly when the load is in MEM,
and fwd_value_mem (via load_data_mem) is already stable by then --
forwarding covers a load exactly the same way it covers a plain ALU
result. This is a direct benefit of a design decision made for a
completely different reason (matching real SRAM timing) paying off
unexpectedly here.

Control hazards unchanged from stage 2 (still EX-resolved, always-
flush) -- that's stage 3b.

**Verification**: both existing pipeline testbenches (stage 1's
hazard-free program, stage 2's hazard-exercising program) pass
unchanged on the first run with no further fixes needed -- a good
sign after stage 2 needed two real bug fixes to get right. Measured
stage 2's test program completing (last register write, x30) in just
39 cycles with forwarding, versus not having completed even by cycle
44 in stage 2's own stall-based trace -- a real, substantial speedup,
not just a correctness-preserving refactor. Full regression (12
existing testbenches + both pipeline tests) all pass.

## 2026-10-17 — Pipelining Stage 3b: early branch resolution

Moved branch resolution from EX to ID, on top of stage 3a's
forwarding. A second ALU instance (u_alu_id) reuses decoder.sv's
existing branch setup (alu_src_b_o=0, alu_op_o=SUB/SLT/SLTU by funct3
-- same comparison stage 2/3a did in EX) fed from ID's own, now-
forwarded operands. Resolving one stage earlier halves the
misprediction penalty for a taken branch: only one wrong-path
instruction is ever in flight (whatever was in IF the cycle the branch
was in ID), not two.

**Deliberate scope line, not an oversight**: JAL/JALR stay EX-resolved,
unchanged from stage 2/3a. JAL needs no register at all (target =
pc+imm) so moving it would have been free, but JALR needs rs1, and
giving it the same treatment would mean forwarding into ID for JALR's
target too, on top of what branches already need, for a smaller win
than branches (less frequent in the riscv-arch-test data already
measured this session -- see the 2026-10-17 sweep entry's per-test
load/branch counts).

**Early resolution needs its own forwarding into ID**, separate from
stage 3a's EX-stage forwarding (which only feeds EX, and EX doesn't
forward to itself): a new fwd_value_ex covers the immediately
preceding instruction, still in EX when the branch is in ID -- a
producer this close wasn't reachable by stage 3a's forwarding at all.
fwd_value_mem/wdata_wb are reused unchanged from stage 3a for the
MEM/WB-stage cases.

**One residual case forwarding genuinely can't cover, not a workaround
for a design gap**: if that immediately-preceding producer is itself
a LOAD, fwd_value_ex has nothing valid to offer -- the loaded value
doesn't exist yet (dmem hasn't even captured its address until the
EX->MEM edge). stall_branch_on_ex_load catches exactly this and
stalls the branch for the one cycle it takes for the load to reach
MEM, where fwd_value_mem (already proven sufficient for loads in stage
3a) takes over. Applied the stage 2 lesson immediately this time
rather than rediscovering it: the same hold_i/pc_id-freeze pattern
that stage 2 got wrong on the first attempt (pc_id racing ahead of a
frozen instr_id, corrupting pc-based arithmetic) was built correctly
from the start here, and the new test case for this specific scenario
(see below) passed on the first real run with no further fixes
needed.

**Verification**: added a new case to pipeline_stage2.S/
tb_core_pipelined_stage2.sv specifically exercising this residual
stall -- a store/load pair followed immediately by a branch comparing
the just-loaded value, with a dead instruction that must be skipped
and a live one that must execute. All checks pass, including the two
pre-existing pipeline tests unchanged. Full regression (12 existing
testbenches + both pipeline tests) passes. Measured the (now
38-instruction) test program's final write landing at cycle 44 -- close
to the theoretical stall-free minimum (~42: 38 instructions + 4-cycle
fill), with the gap matching the one expected residual stall.

This completes the originally-scoped 3-stage pipelining plan (pipeline
registers -> stall-only correctness -> forwarding + early branch
resolution). Still open, deliberately deferred: re-measuring
CoreMark/MHz and the full riscv-arch-test sweep against
core_pipelined.sv (currently only exercised by its own two targeted
test programs, not the broader suites core.sv already passes), and
the FPGA LUT/FF number that motivated starting this whole pipelining
effort -- imem_pipelined's registered read should now map to real
BRAM cleanly, but that hasn't actually been attempted yet.

## 2026-10-17 — core_pipelined.sv's first riscv-arch-test run: 44/44 PASS, one real bug found and fixed

Built tb_riscv_arch_test_pipelined.sv (mirrors tb_riscv_arch_test.sv,
adjusted for core_pipelined's hierarchy -- no gen_dmem_ff wrapper,
dmem is u_dmem directly) and generalized run_arch_test_sweep.sh to
take a testbench name argument. First run: **44/44 TIMEOUT** -- every
single test, including I-nop-00, the simplest one.

Traced it down to a genuine infinite loop (PC cycling 0x2340/0x2344/
0x2348 forever -- a `j <self>` instruction behaving exactly as
designed, structurally correct hardware). The real question was how
execution got there at all: a backward trace from the first entry
into that address range led to an AUIPC+JALR "far call" idiom (`auipc
ra, 0x2; jalr -92(ra)`, a standard compiler-generated pattern for a
PC-relative call beyond a 12-bit immediate's reach) immediately
followed by the callee's own `ret` (`jalr x0, ra, 0`). The JALR
computed its own target correctly (confirmed by EX-stage forwarding
correctly picking up the preceding AUIPC's result). The `ret`
afterward did not: it computed a target of 0x2340 instead of the
correct return address, landing in dead code instead of coming back.

**Root cause: a real gap in the forwarding design, not a JALR-specific
bug.** The original JALR's own return-address write lands in the
regfile at the exact same cycle `ret`'s ID stage reads it -- `ret` is
effectively "immediately next" in pipeline terms even though it's far
away in static code, because the JALR's own redirect collapsed the
distance. This same-cycle producer-WB/consumer-ID coincidence is
exactly what happens whenever a producer and consumer are 3
instructions apart (in program order, or effectively that close via a
redirect): the plain regfile read misses it (BYPASS_EN=0, no same-
cycle write-then-read forwarding), and by the time the consumer
reaches EX the cycle after, the producer has already fully drained
past WB with nothing left in EX-stage or ID-stage forwarding to catch.
Neither stage 3a's EX-stage forwarding nor stage 3b's branch-specific
ID-stage forwarding checks this particular timing window -- and none
of this project's own hand-written hazard tests happened to test
exactly 3-instructions-apart (1 and 2 were covered explicitly; 10+ was
stage 1's hazard-free baseline), so nothing caught it until a real,
externally-generated program did.

**Fix: enabled regfile.sv's own BYPASS_EN**, not more forwarding
paths. regfile.sv already had this parameter, built and documented for
exactly this situation ("Disable it for a single-cycle core; enable it
once writeback is a latched pipeline register") -- core_pipelined.sv
is now that pipeline, and wdata_wb is a combinational function of
MEM/WB-stage REGISTERED values, not a live same-cycle signal looping
back through the regfile's own outputs, so this is the documented-safe
case, confirmed by rereading regfile.sv's own bypass logic before
relying on it. One-line fix, universal: it corrects the ID-stage read
for every instruction type, not just the one that exposed it.

**Verification**: re-ran the sweep -- 44/44 PASS. Cycle counts are
directly comparable to the single-cycle core's own numbers from the
earlier sweep: load-heavy tests improved meaningfully (I-add-00: 4577
-> 4199; I-lw-00: 1242 -> 1254, roughly flat since this one isn't
load-dependency-heavy), JAL-heavy tests are roughly flat or slightly
worse (I-jal-00: 16372 -> 16656 -- expected, JAL still costs its full
2-bubble EX-resolved penalty every time, unoptimized by design this
round). Added a small, dedicated regression test (pipeline_bypass.S /
tb_core_pipelined_bypass.sv) reproducing the exact 3-apart timing with
a plain ADD, isolated from the specific AUIPC+JALR+ret shape that
first exposed it -- passes. Full regression (12 single-cycle
testbenches + all 3 pipelined hand-written tests) unaffected.

## 2026-10-17 — riscv-tests confirmed blocked on missing Zicsr/trap support, not just deprioritized

Revisited the 2026-10-13 Track B note ("riscv-arch-test's unprivileged
suite as a lighter-weight alternative to riscv-tests, which needs
Zicsr + trap handling we don't have at all") to check whether that
was still accurate before treating riscv-tests as a quick, independent
task. Cloned riscv-tests + its env submodule and read env/p/
riscv_test.h directly rather than relying on the earlier note's own
memory of why it was skipped.

**Confirmed, with the actual macro text, not just reasoning**:
RVTEST_CODE_BEGIN -- the shared boilerplate every single test file in
every riscv-tests suite uses, including rv32ui (the "unprivileged"
base integer suite, the closest analog to what we already pass via
riscv-arch-test) -- writes mtvec/pmpaddr0/pmpcfg0/mnstatus/satp/mie/
medeleg/mideleg/mepc, reads mhartid, executes mret (a privileged
instruction), and the ENTIRE pass/fail reporting mechanism
(RVTEST_PASS/RVTEST_FAIL) is built on ecall triggering a trap into a
trap_vector handler that reads mcause to decide what happened. None of
this is optional or DUT-configurable the way riscv-arch-test's
rvmodel_macros.h is -- it's baked directly into riscv-tests' own
shared environment header.

This core has no CSRs, no privilege modes, and no trap handling of any
kind (opcode 1110011/SYSTEM is entirely unimplemented in decoder.sv).
Running riscv-tests as-is isn't a configuration problem to work around
with a custom macro file the way riscv-arch-test's DUT-config system
allowed -- it would require actually implementing Zicsr and basic
trap/exception handling first, a new category of core functionality
on the same scale as the pipelining work just finished, not a quick
task to fit in alongside the Vivado investigation.

**Not pursuing this further without an explicit decision to take it
on** -- CLAUDE.md's Correctness Gate lists "riscv-tests: PASS" as a
requirement, and significant performance work (the whole pipelining
effort) has already happened without it, so this is a real, known gap
worth flagging plainly rather than quietly deferring again. The
practical choice is between (a) implementing Zicsr + traps for real
(the textbook-correct path, substantial scope) or (b) treating
riscv-arch-test's rv32i/I + Misalign 44/44 pass as the de facto
correctness gate for what this core actually implements, and either
formally revising CLAUDE.md's gate to say so or leaving riscv-tests as
an explicitly deferred, scope-gated future item. Either is a real
decision, not something to default into.

## 2026-10-18 — First real CoreMark/MHz number: 1.218 on the single-cycle core

Ported CoreMark (eembc/coremark's own "barebones" target, the
dedicated bare-metal porting path) to this core -- sw/coremark/
(core_portme.c/h, ee_printf_stub.c, crt0.S, link.ld). CLAUDE.md's
primary metric, never measured before now.

**No real timer needed, by design, not by accident**: CoreMark/MHz =
iterations * 1e6 / cycles (confirmed directly from core_main.c's own
scoring code, not assumed) -- the clock-frequency terms cancel out
algebraically, so the ratio doesn't depend on any assumed Hz value.
barebones_clock() is a meaningless free-running counter; the real
cycle count is measured externally by the testbench, same halt-and-
watch pattern as every riscv-arch-test run. Avoided needing a real
timer peripheral or UART entirely -- this core has neither.

**Validation is automatic, not just "ran to completion"**: CoreMark's
own core_main.c already carries known-good reference CRC values for
list/matrix/state and compares against them internally
(results[i].err), before portable_fini() is ever called. Reading
res->err back (via the same offsetof trick used to recover the whole
core_results struct from portable_fini's narrower core_portable*
pointer -- core_main.c itself untouched, same "files used without
modification" spirit the porting guide asks for) gives a real
pass/fail signal sourced from CoreMark's own reference data, not
something hand-rolled.

**Two real bugs found getting here**:
1. GNU ld places `*(.text)` glob matches in link/command-line order,
   not program order -- crt0.S being last on the compile command line
   put `iterate()` at address 0, not `_start`. This core's PC
   hardware-resets to 0 with no ELF-entry-point mechanism (unlike a
   loader reading e_entry), so whatever's physically there runs
   first. Fixed the same way riscv-arch-test-config/link.ld already
   does: a dedicated `.text.init` section, explicitly placed first.
2. dmem.sv (unlike imem.sv) has no INIT_FILE of its own -- it starts
   empty, meant to be populated by runtime stores, not pre-loaded
   static data. Forgot to $readmemh CoreMark's .rodata/.data content
   into it at all. Symptom: a GCC-generated switch-statement jump
   table read back 0 instead of a real code address, jumping to
   address 0 and silently restarting the entire program from _start
   -- looked at first like a periodic infinite loop bug in the core
   itself; traced it down (ALU/register value dump at the exact
   dispatch cycle, then comparing the computed address's content
   against what the ELF and the generated hex file actually say should
   be there -- both correct) to the testbench simply never having
   loaded dmem at all.

Also generalized riscv-arch-test-config/elf_to_hex.py to accept
optional section-name arguments (defaulting to its original
hardcoded names, so the existing 44-test sweep is unaffected) rather
than writing a separate, duplicate extraction script for CoreMark's
plain `.text`/`.rodata`/`.data` section names.

**Result** (ITERATIONS=1, -O2, rv32i/ilp32 -- disclosed per CoreMark's
own run rules, which require the compiler flags used to be stated):
halts correctly at cycle 820861, crc=0xe714 crclist=0xe714
crcmatrix=0x1fd7 crcstate=0x8e3a, **err=0 (exact match against
CoreMark's own known-good reference)**.

**CoreMark/MHz = 1.218233.**

Against CLAUDE.md's own reference ladder: SERV ~0.14, PicoRV32 ~0.9,
VexRiscv small/full 1.4/3.9, SiFive E31 ~3.5, Apple M4 ~2.7 -- this
single-cycle core already sits between PicoRV32 and VexRiscv-small,
ahead of PicoRV32 specifically, without the pipeline at all. Already
inside CLAUDE.md's own "realistic near-term target: 1.0-1.5
CoreMark/MHz with a basic 5-stage pipeline" -- reached before the
pipeline that target assumed.

core_pipelined.sv's own CoreMark run is still in progress as of this
entry (needed more than the 2M-cycle budget that worked for the
single-cycle core -- being investigated: genuinely more total work
from an architectural difference, or a new bug, same as the two
above). Will follow up once resolved.

## 2026-10-18 — core_pipelined.sv: wrong-path branches could override a correct redirect

Running CoreMark against core_pipelined.sv (see the entry above) hit a
genuine infinite loop: PC never progressed past 0x2350, looping
forever. Confirmed with the same retirement-sequence diff technique
used for the earlier BYPASS_EN bug (log every (rd, wdata) write from
both core.sv and core_pipelined.sv given the identical program, diff
the sequences) -- single-cycle completes correctly in 620601
retirements; the pipeline was still retiring instructions well past
1.5 million with no end, confirming genuine non-termination, not just
slower execution of the same work.

**Root cause**: a wrong-path branch -- one sitting in ID only because
an OLDER EX-stage JAL/JALR redirect landed on it (flush this cycle, or
flush_d the cycle after) -- still independently evaluates its own
branch condition using whatever operands it happens to have, and nothing
stopped its conclusion from redirecting pc_next. The ID/EX bubble
(flush||flush_d||flush_id_d) already correctly suppresses that
instruction's own register-write side effects, but that bubble has no
say over pc_next, which flush_id drives on its own, independent path.
Traced via a cycle-by-cycle signal dump at the exact divergence point
(found by diffing retirement sequences until the first difference,
then working backward instruction by instruction): a plain `addi
s3,s3,1` (CoreMark's own per-algorithm dispatch loop counter) silently
never incremented, because the wrong-path branch sitting in ID at that
exact moment kept redirecting PC back to the top of the enclosing
block instead.

This is specifically NOT symmetric with flush (EX-resolved,
JAL/JALR): flush is computed from jal_ex/jalr_ex, which are already
registered, already-bubbled signals -- a wrong-path instruction's
jal_ex is already forced to 0 by the time it would matter. flush_id/
stall_branch_on_ex_load, by contrast, are computed combinationally,
fresh every cycle, directly from the ID-stage decode with no bubble
gating of their own -- that's the actual gap, not a general pattern
needing a symmetric fix on the EX side too.

**Fix**: gated both flush_id and stall_branch_on_ex_load with
`!(flush || flush_d)` -- a wrong-path branch's conclusion is simply
never allowed to redirect pc_next, regardless of what it concludes.
Re-ran the full regression (12 single-cycle testbenches, all 3
pipelined hand-written tests, the 44-test riscv-arch-test sweep) --
all still pass, confirming the fix doesn't disturb anything already
correct.

**Result after the fix**: CoreMark no longer hangs -- halts at cycle
29884. But err=3 (CRC mismatch): crclist is computed (wrong value) and
crcmatrix/crcstate are still exactly 0, meaning those benchmarks never
actually ran. A second, different-shaped bug: a retirement-sequence
diff against the single-cycle core's correct run shows the pipeline
now *skipping* a small cluster of retirements partway through
core_bench_list's own internal loop (not an infinite loop this time --
the program still terminates, just having silently dropped some work
along the way), recurring at a consistent spacing. Not yet root-
caused. Flagging this honestly as open rather than treating "it
halts now" as "it's correct" -- CoreMark's own CRC check is exactly
what caught this, not a hand-waved assumption that the first fix was
sufficient.

core.sv's own CoreMark run (the 1.218 CoreMark/MHz result in the
entry above) is unaffected by any of this -- these bugs are specific
to core_pipelined.sv's early-branch-resolution logic, not shared RTL.

## 2026-10-18 — Vivado installed in WSL2; blocked on license activation

Deviates from CLAUDE.md's written plan ("Vivado: native Windows") --
a deliberate change, not drift: F4PGA/Yosys genuinely cannot produce
a usable full-core LUT number for either core (see the 2026-10-17
fpga_top_pipelined entries -- it never maps imem to real BRAM
regardless of program content, likely a VPR-specific limitation, not
something an RTL attribute can route around). Vivado is Xilinx's own
tool with no VPR abstraction layer in the way, and CLAUDE.md already
names it the reference/sign-off tool for exactly these numbers --
getting it running was worth doing now rather than waiting for a
native-Windows setup session. The synthesis-only use case (what's
needed right now) doesn't need the native-Windows pieces CLAUDE.md's
plan was actually protecting (JTAG/USB hardware programming, which
still needs usbipd-win or native Windows either way, unaffected by
this).

**Install**: AMD's Unified Installer (Makeself self-extracting
archive) supports a fully headless, no-GUI batch flow --
`xsetup -b ConfigGen` to generate a config file, edited to select only
Artix-7 device support (Modules= line, one entry set to :1, everything
else :0) plus a real destination path, then
`xsetup -b Install -c <config> -a XilinxEULA,3rdPartyEULA`. Two real
mistakes made getting the batch flags right, both self-correcting from
the tool's own error messages rather than guessed: `-b ConfigGen`
without `-p`/`-e` drops into an interactive product/edition menu that
loops forever writing "Not a valid choice" to a log file at the
reactive menu was fed EOF (caught and killed before it did real damage
-- the log had already reached 2.3GB in a few minutes, cleaned up
after); and the edition name "Vivado ML Standard" doesn't exist --
the installer's own error message states the correct one ("Vivado
Design Suite") directly.

`AuthTokenGen` (needed before the real download/install can proceed)
reads an AMD account email and password interactively from stdin --
a genuine, correctly-identified blocker, handled by asking the user to
run that one command themselves in their own terminal rather than
asking them to paste credentials into this session at all. Confirmed
in docs/design-notes.md's broader context: this is the kind of
account-gated step that needs a human in the loop, not something to
work around.

**Locale bug, worked around without root**: the installed Vivado
binary hard-fails with a C++ runtime exception
(`std::runtime_error: locale::facet::_S_create_c_locale name not
valid`) because `en_US.UTF-8` isn't generated on this WSL2 image, and
Vivado's own startup script (`rdiArgs.sh`) unconditionally
`export`s `LC_ALL=en_US.UTF-8`, overriding anything set beforehand --
so simply setting `LC_ALL=C` first doesn't help. The suggested fix
(`sudo locale-gen`) needs root, which isn't available this session.
Worked around entirely without root: `localedef -i en_US -f UTF-8
~/.locales/en_US.UTF-8` compiles the locale data into a user-owned
directory (doesn't touch the system archive, so no root needed), and
setting `LOCPATH=~/.locales` before invoking vivado lets glibc's
actual `setlocale()` call find it -- confirmed this resolves the real
C++ exception, even though the bash-level warning message still prints
(that check specifically uses `locale -a`, which doesn't scan LOCPATH,
a separate cosmetic-only gap). `vivado -version` runs cleanly with
this in place.

**Currently blocked, genuinely, not something to route around**:
running an actual synthesis job (`vivado -mode batch -source
fpga/vivado_synth.tcl -tclargs fpga_top`) fails with "Vivado Design
Suite cannot be launched because a valid license was not found."
Confirmed via a web search (not guessed) that even WebPACK's free tier
requires generating a node-locked license through Xilinx's own web
portal while signed into the account used to download the installer
(select "Vivado Design Suite: HL WebPACK, Node-Locked License",
generate, receive the .lic file by email) -- this machine's WSL2
network adapter reports MAC `00:15:5d:d3:ec:86` as a candidate host ID
if the portal asks for one, though WSL2 virtual adapters aren't
guaranteed stable across reboots, worth flagging rather than assuming.
Checked for a bundled, no-license-needed path first (found
XilinxFree.lic, but confirmed by content inspection it only covers
free IP cores like XAUI, not the base tool license actually
blocking this) before concluding this needs the user's own account
action -- same shape as AuthTokenGen, a credential-gated web step,
not a technical gap to engineer around.

**Next, once unblocked**: fpga/vivado_synth.tcl (already written,
2026-10-17) runs full synth->opt->place->route->
report_utilization/report_timing_summary for fpga_top or
fpga_top_pipelined against the real Arty A7-35T part
(xc7a35tcsg324-1), using fpga/arty_a7_35t.xdc's pin assignments
(fetched verbatim from Digilent's own official master XDC). PicoRV32's
own published "regular" config Xilinx-7-series number (908 Slice LUTs,
48 as memory, ~250MHz, itself measured via Vivado's own
report_utilization per a verified web search) is the direct comparison
point once a real number exists.

## 2026-10-18 — License activated; first real Vivado synthesis numbers, and a real dmem.sv finding

**License unblocked.** User generated a node-locked license through Xilinx's
account portal (Vivado Basic Tier, the current name for the WebPACK-equivalent
free tier -- the old "HL WebPACK, Node-Locked" name from older documentation
no longer appears in the portal). Host ID confirmed authoritative via Vivado's
own `lmutil lmhostid` (not just `ip link`'s MAC report, though they agree):
`00155dd3ec86`. License file installed at `~/.Xilinx/Xilinx.lic`
(`$XILINXD_LICENSE_FILE`) -- `vivado -mode batch` now reports "A valid Vivado
Design Suite BASIC license has been detected," expires 2027-10-18.

**fpga_top (single-cycle core) -- first real synthesis attempt failed, for a
real and useful reason.** `synth_design` itself completed, but `place_design`
hit a hard DRC error: the design needs 35,624 LUTs against the XC7A35T's
20,800 available (171%) -- not a close miss, a design that doesn't fit this
part at all as currently built.

Root cause, confirmed directly from the synthesis log, not guessed:
`dmem.sv`'s write process does `mem[addr0]<=...; mem[addr1]<=...;
mem[addr2]<=...; mem[addr3]<=...` (up to 4 independent byte writes per
process, for a word store) -- Vivado's own warning is explicit:
"Trying to implement RAM 'mem_reg' in registers. Block RAM or DRAM
implementation is not possible... RAM has multiple writes via different
ports in same process." Confirmed via `report_utilization`: LUT as Memory
= 0, 1024 individual byte flip-flops instead, each needing its own
write-enable decode logic compared against up to 4 possible addresses
every cycle, and the output read mux built the same way -- O(size) LUT
cost instead of O(log size), which is why it explodes the way it does.

Isolated how much of this is dmem-size-driven vs. core-logic-driven with
three quick synth-only (no place/route) runs, varying only
DMEM_DEPTH_BYTES: 16 bytes -> 1598 LUTs, 256 bytes -> 11608 LUTs (55.8%,
fits), 1024 bytes (the actual default) -> 35624 LUTs (171%, doesn't fit).
Confirms the core logic itself is reasonably sized -- 1598 LUTs is 1.76x
PicoRV32's published 908-LUT reference number, respectable for a first,
unoptimized single-cycle design -- and the entire overage is dmem's
write/read logic, which scales almost linearly with size instead of
logarithmically like real RAM addressing would. All three were throwaway
diagnostic edits to fpga_top.sv, reverted immediately after reading each
report; nothing here is a permanent RTL change.

**This is a real architectural tension, not a quick fix.** The obvious
fix -- a word-aligned array with Xilinx's native byte-write-enable BRAM
primitive (4-bit byte enable + one write address) -- only works when a
store stays within one 4-byte-aligned word. riscv-arch-test's own
Misalign-sw-00.S (currently passing, part of the 44/44) explicitly tests
`sw x8, 1(x14)` -- a word store at a non-word-aligned offset, which
genuinely spans two different words (bytes 1-3 of word N, byte 0 of word
N+1). A single Xilinx BRAM write port can't do two different words in
one cycle, so a naive byte-enable rewrite would silently break that
passing test. Making it work for real would mean detecting the
boundary-crossing case and splitting it into two sequential writes --
a real, multi-cycle change to dmem's timing contract, which means
core.sv's (and core_pipelined.sv's) stall logic needs to know about it
too. That's a pipeline-timing-affecting redesign, not a local edit to one
module -- flagging it as an open decision rather than picking an
approach alone, per this project's own stated principle about not
writing something unsupervised that goes beyond what was asked.

**The genuinely good news: imem_pipelined.sv's BRAM bet paid off, with
the real tool.** F4PGA/Yosys never inferred BRAM for either core's imem
regardless of what was tried (see the 2026-10-17 entries) -- the whole
reason pipelining was partly motivated by registering imem's read first.
Tested directly against fpga_top_pipelined.sv (dmem shrunk to 16 bytes
for this check, same throwaway-diagnostic pattern as above, to isolate
imem's own behavior from dmem's known issue): `report_utilization`'s
Memory section shows `RAMB18E1: 1` -- one real Block RAM tile allocated.
Confirmed, not assumed -- the registered-read fix this project made to
imem_pipelined.sv specifically to enable this now demonstrably works,
with the tool that can actually show it. core_pipelined's own LUT count
at this (dmem=16) size: 3182 -- roughly 2x the single-cycle core's 1598,
a reasonable, expected cost for 5-stage pipeline registers, forwarding,
and hazard logic, now with imem riding on real BRAM instead of LUTs.

**Net state**: a real, trustworthy core-logic-only LUT baseline exists
for both cores (1598 single-cycle, 3182 pipelined, both with imem on
real BRAM for the pipelined case) -- genuinely comparable in spirit to
how PicoRV32's own reference number is usually quoted (core logic, not
a large attached memory). A full, realistic board build (with enough
dmem to run something like CoreMark, not just a 16-byte placeholder)
is blocked on resolving the dmem write-pattern issue above -- an open
decision, not a tooling blocker, surfaced here for that reason rather
than pushed forward unilaterally.

## 2026-10-18 — dmem.sv rewritten for BRAM inference; misaligned accesses that cross a word boundary are no longer supported in hardware (decision: "option B")

**The decision.** RISC-V's own unprivileged spec does not require hardware
support for misaligned loads/stores at all -- it defines dedicated
exception codes (Load Address Misaligned = 0x4, Store/AMO Address
Misaligned = 0x6) specifically so an implementation can trap and let
software/the execution environment handle it instead
(https://docs.riscv.org/reference/rva20-rvi20-rva22/rvi20.html). Trapping
isn't a hack; it's a spec-sanctioned, common choice -- PicoRV32 and SERV
both make it by default. Decided to follow that precedent here: dmem.sv no
longer supports a byte/halfword/word access whose bytes span two different
4-byte words (e.g. a word store at a non-multiple-of-4 address). This core
has no CSR/trap infrastructure yet (a separate, already-flagged gap), so
"trap" isn't literally available as a behavior right now -- the
boundary-crossing case is simply not performed: a store doesn't write the
bytes that would land in the next word, and a boundary-crossing load
returns 0 rather than silently-plausible-looking garbage. A
within-a-word misaligned access (e.g. a halfword store at byte offset 1)
is still fully supported -- only the crossing case is cut.

**Why this needed deciding at all, not just fixing.** dmem.sv's old
byte-indexed flip-flop array supported arbitrary misalignment for free
(every byte was independently addressable), but synthesis logged why
that's expensive: Vivado's own warning named the problem directly (see
yesterday's entry) -- both the read and write processes touched multiple
independent byte addresses in a single always_ff block, which blocks
BRAM/DRAM inference entirely. The obvious BRAM-friendly fix (a word array
with Xilinx's native byte-write-enable port) can only address one word
per cycle. Making boundary-crossing accesses correct under that
constraint means detecting the crossing case and splitting it into two
sequential word accesses -- a real multi-cycle change to dmem's timing
contract, which means core.sv's and core_pipelined.sv's stall logic would
need to know about it too. That's pipeline-timing-affecting work, not a
local edit to one module, which is why it was surfaced as an open
decision rather than picked unilaterally.

**The rewrite.** dmem.sv's storage changed from `logic [7:0]
mem[0:DEPTH_BYTES-1]` to `logic [31:0] mem[0:DEPTH_BYTES/4-1]`. Writes now
use a single word-aligned address with a 4-bit per-byte write-enable
(`if (byte_we[i]) mem[word_addr][8*i+:8] <= wlane_i;`, one such statement
per lane, all against the same address) -- this is Xilinx's own
documented byte-enable BRAM inference template. Reads are a single-address
registered read of the whole word (`rdata_word_q <= mem[word_addr];`),
with sub-word extraction (byte/halfword select, zero-extension) done
combinationally one cycle later against the registered byte offset and
size -- not via multiple independent memory reads, which was the read
side's own version of the same inference-blocking problem the write side
had. The external interface (addr_i/we_i/wdata_i/size_i/rdata_o, and the
one-cycle read latency core.sv's load_wait already accounts for) is
unchanged -- this is purely an internal restructuring, not a timing or
pipeline change, confirmed by every hand-written testbench and both
CoreMark runs producing bit-identical results to before the rewrite (see
Verification below).

**Verification.**
- tb_dmem.sv (the dedicated unit test): passes outright, unmodified --
  none of its existing cases happen to cross a word boundary, so it
  directly confirms the common-case behavior (word readback, byte/
  halfword readback with correct endianness, neighbor-preserving byte/
  halfword writes) is correct.
- Full hand-written regression (16 testbenches): all pass except
  tb_dmem_sram and tb_core_loadstore_sram, confirmed via `git stash` to
  fail identically before this change too (a pre-existing, unrelated
  missing-SRAM-macro-file environment issue, not caused by this rewrite).
  tb_core_gcc needed a real fix -- it directly poked dmem's internal
  array byte-by-byte (`DUT...mem[0]=8'd10; DUT...mem[1]=8'd0; ...`) to
  preload test data; updated to one word-wide poke per index, matching
  the new layout.
- riscv-arch-test-config/elf_to_hex.py: dmem's hex output switched from
  write_byte_hex to write_word_hex (already existed, already used for
  imem) -- same little-endian word packing, now applied to both memories.
- sim/tb_coremark.sv, tb_coremark_pipelined.sv,
  tb_riscv_arch_test{,_I_add,_pipelined}.sv: all had hierarchical
  references to dmem's mem[] array (direct $readmemh targets, and
  HALT_INDEX/REPORT_INDEX reconstructed as 4 concatenated byte reads) --
  updated to single word-indexed reads/writes (word index = byte
  address / 4, since every address used was already word-aligned).
- **CoreMark, core.sv (single-cycle): bit-identical to before the
  rewrite** -- halts at cycle 820861, CoreMark/MHz = 1.218233, err=0
  (CRCs match CoreMark's own known-good reference). Confirms the rewrite
  is functionally transparent for real compiled code: GCC never emits a
  boundary-crossing access on its own.
- **CoreMark, core_pipelined.sv: also bit-identical to before** -- halts
  at cycle 29884, err=3, crcmatrix/crcstate=0. This is the separate,
  already-documented, not-yet-root-caused bug from yesterday's entry
  (core_bench_matrix/state never actually running) -- confirmed unrelated
  to today's change, since nothing about it moved.
- **riscv-arch-test sweep, both cores: 39/44 PASS (was 44/44)**, and the
  5 failures are exactly Misalign-lh-00, Misalign-lhu-00, Misalign-lw-00,
  Misalign-sh-00, Misalign-sw-00 -- identical failure set on core.sv (via
  tb_riscv_arch_test) and core_pipelined.sv (via
  tb_riscv_arch_test_pipelined). Nothing else regressed. This is exactly
  the expected, accepted cost of the option-B decision above, not a
  surprise -- tracked explicitly in docs/metrics.md rather than left out
  of the pass count.

**Vivado proof that the fix actually solves the resource problem.**
Temporarily (now a real, likely-permanent change, not one of the
throwaway diagnostic edits from yesterday) gave fpga_top.sv's core
instantiation DMEM_DEPTH_BYTES(65536) -- a real, CoreMark-capable 64KB,
not a placeholder. `synth_design` against xc7a35tcsg324-1:
**972 Slice LUTs (4.67% of 20800)** and **16 Block RAM Tiles (RAMB36E1)**
for the full 64KB dmem. No RAM-inference warning this time. 972 LUTs is
*below* PicoRV32's published 908-LUT reference's nearby neighborhood --
essentially on par -- and lower even than yesterday's isolated
"core-logic-only" baseline of 1598 LUT (measured with a 16-byte dmem
placeholder), because at 16 bytes Vivado still built small FF-based
storage with real decode overhead, while at 64KB it cleanly maps to real
BRAM with zero residual LUT cost. This is the real payoff of today's
rewrite: dmem no longer competes with core logic for LUT budget at all,
regardless of how large it gets, up to the board's BRAM capacity
(~900Kbit / ~112KB across 50 tiles on the Arty A7-35T).

**Full place & route, fpga_top (core.sv), real numbers, not estimates.**
Routed successfully (no errors) against xc7a35tcsg324-1 at the board's
default 100MHz constraint (fpga/arty_a7_35t.xdc, fetched verbatim from
Digilent's own master XDC). Post-route: **1042 Slice LUTs (5.01%), 541
Slice Registers (1.30%), 16 Block RAM Tiles (RAMB36E1, 32%)** -- LUT
count moved up slightly from synth-stage's 972 (place/route-driven
replication and optimization, routine and expected, not a red flag).
Timing: **WNS = -1.791ns at the 10ns/100MHz constraint** -- doesn't
close at 100MHz as-is, giving a real achievable Fmax of roughly
1/(10+1.791)ns ≈ 84.8MHz. Not surprising for a single-cycle design
(the entire instruction -- fetch, decode, ALU, and now a real
synchronous-read BRAM access -- has to complete within one clock
period, with no pipeline stages to break the critical path up); this is
exactly the kind of number a 5-stage pipeline exists to fix, and
core_pipelined.sv's own routed Fmax is the direct way to check whether
it does.

**core_pipelined.sv, same real memory size -- and a genuinely new
finding, not a regression.** fpga_top_pipelined.sv given the same
DMEM_DEPTH_BYTES(65536) override, run through the identical full
place & route flow. This is the FIRST time this core has ever reached
place & route at all -- previously it never got past the same
LUT-over-budget DRC failure fpga_top hit (dmem's old array blocked
inference for both cores identically), so there is no "before" number
for this core's real timing to regress from. Post-route: **2393 Slice
LUTs (11.50%), 1588 Slice Registers (3.82%), 16 RAMB36E1 + 1 RAMB18
(16.5 BRAM tiles, 33%)** -- confirms both imem_pipelined (the
2026-10-17 registered-read fix) AND dmem now map to real BRAM in the
same design, not just in isolation.

Timing is the real story: **WNS = -9.329ns at 100MHz** -- Fmax ≈
1/(10+9.329)ns ≈ 51.7MHz, actually *worse* than the single-cycle
core's ≈84.8MHz, which is backwards from what pipelining is supposed
to buy. Read the actual critical path (`report_timing`, not just the
summary number) rather than guessing: the path starts at
`u_core/u_dmem/mem_reg_2_3` (a dmem BRAM read), runs through
load-data byte/halfword extraction, through several forwarding muxes,
through a long `flush_id_d`-related LUT/CARRY4 chain (the early-
branch-resolution hazard/flush network from the 2026-10-17 and
2026-10-18 pc_next-redirect fixes), and lands on `u_core/u_pc/
q_o_reg[30]/D` -- the PC register itself. 27 logic levels, 19.17ns of
data path delay. In plain terms: a load's result can flow all the way
from a BRAM read through forwarding and into an immediately-following
branch's PC redirect, all within the budget of one clock cycle, and
that chain is simply too long for 100MHz on this part. This is a
genuinely new, substantive finding -- not something today's dmem
rewrite caused (the same forwarding/hazard network existed before
today; what's new is just that a real routed design now exists to
measure it on at all) -- and a real scope decision (where to break
that path up, e.g. delaying flush_id by a cycle or adding a pipeline
register in the hazard network) that wasn't asked for and isn't
decided here. Flagging it as open rather than picking a fix
unilaterally, same reasoning as the dmem decision above.

**Bottom line on resources, both cores, with a real 64KB memory:**

| | LUT | FF | BRAM tiles | WNS @ 100MHz | Est. Fmax |
|---|---|---|---|---|---|
| core.sv (single-cycle) | 1042 (5.0%) | 541 (1.3%) | 16 | -1.791ns | ~84.8MHz |
| core_pipelined.sv | 2393 (11.5%) | 1588 (3.8%) | 16.5 | -9.329ns | ~51.7MHz |

Both comfortably fit the Arty A7-35T's LUT and BRAM budget. Neither
currently meets the board's native 100MHz. The pipelined core's own
Fmax being *lower* than the single-cycle core's, despite having
better IPC on paper, is the real headline here -- it means the
pipelined core is not yet a strict improvement in wall-clock terms,
only in cycle count, until the load-to-branch critical path is
addressed.

## 2026-10-18 (cont'd) — Phase 1 fix: core_pipelined.sv's CoreMark matrix/state bug (flush_id_d gap)

Root cause found via the same lockstep retirement-sequence-diff
methodology used for the original wrong-path-branch bug: ran CoreMark
on both cores from scratch, diffed the full register-write sequences,
found the first real divergence (not just a missing-retirement cluster
this time, a genuine wrong VALUE) at a `lw s3,0(s3)` in
core_list_mergesort. Traced backward from there with targeted signal
dumps (first at the instruction/PC level, then down to flush/flush_id/
flush_id_d/branch_taken_id/pc_next on specific cycles) until the exact
mechanism was visible.

**The bug**: core_list_mergesort has two branches back-to-back --
`bgtz s0,41c` immediately followed by `blez s4,48c`. When the first
one's flush_id correctly fires (redirecting PC to 0x41c), the second
one is still sitting in ID one cycle later -- the same one-cycle
"wrong-path instruction in flight" window that flush/flush_d exists to
cover for EX-resolved JAL/JALR redirects. This second branch
independently evaluates its own (irrelevant, wrong-path) condition,
concludes true, and its flush_id hijacks pc_next to ITS OWN target
(0x48c) instead of letting the first branch's real redirect (0x41c)
land. The ID/EX bubble (flush||flush_d||flush_id_d) already correctly
suppressed this wrong-path instruction's register-write side effects
-- but, same as the earlier bug, that bubble has no say over pc_next,
which flush_id drives independently.

This is the exact same bug CLASS as 2026-10-18's earlier entry (a
wrong-path branch overriding a correct redirect), just a second,
parallel instance: that fix gated flush_id/stall_branch_on_ex_load
against `flush || flush_d` (wrong-path due to an EX-resolved redirect)
but missed the equivalent case for an ID-resolved one -- `flush_id_d`
(a flush_id fired the cycle before) was already tracked and already
used elsewhere (the ID/EX bubble) but never added to flush_id's own
gate. **Fix**: extended both gates to
`!(flush || flush_d || flush_id_d)`.

Silently corrupting data without ever crashing or hanging (CoreMark
simply finished "too fast," 29884 cycles, by skipping real work) is
exactly why this needed a full retirement-sequence trace down to
signal level -- there was no stack trace or assertion to point at it,
just a CRC mismatch against CoreMark's own known-good reference.

**Verification**: full hand-written regression (16 testbenches) all
pass. riscv-arch-test sweep on both cores: 39/44, identical failure
set (the 5 Misalign tests, unrelated, already-documented limitation)
and identical cycle counts to before this fix -- confirms nothing
that was already correct moved. **CoreMark on core_pipelined.sv: halts
at cycle 957817, err=0, all four CRCs (crc/crclist/crcmatrix/crcstate)
exactly match core.sv's own independently-verified values** --
core_bench_matrix and core_bench_state actually run now, for the first
time.

**CoreMark/MHz, core_pipelined.sv: 1.044041** -- a real, valid number
for the first time. Lower than core.sv's 1.218233, not higher --
honest finding, not hidden: 957817 cycles vs. core.sv's 820861 for the
identical program means the pipeline is currently taking MORE cycles
for the same work, not fewer. Between the two gating fixes this
session (flush/flush_d, then flush_id/flush_id_d), the early-branch-
resolution logic has grown more conservative exactly where it needed
to for correctness -- the resulting stalls are the honest cost of
that, and match the Fmax-is-also-worse-than-single-cycle finding from
earlier today: this pipeline implementation is not yet a clean win on
either axis. That's real information, not a setback -- Phase 2's
critical-path work and this flush_id_d fix both touch the same
hazard/flush subsystem, so there's a real chance a future redesign of
that logic improves both cycle count and Fmax together, rather than
needing two separate efforts.

## 2026-10-18 (cont'd) — Phase 2: fixing core_pipelined.sv's critical path

Root cause confirmed by reading the actual Vivado critical path report
(not guessed): a 3-instruction-deep combinational chain within a
single cycle -- a LOAD's result flows through dmem's sub-word
extraction, forwards into a SECOND instruction's full EX-stage ALU
computation (fwd_value_ex, same-cycle-fresh), and THAT result forwards
again into a THIRD instruction's early-branch comparator (u_alu_id),
through the flush_id_d-gated redirect logic, into the PC register.
Three dependent instructions' worth of logic (load, use, branch)
resolving in one clock cycle -- the actual source of the 27 (then 23)
logic-level critical path found earlier today, not a coding
inefficiency.

**The fix**: removed the EX-stage forward (the fwd_value_ex case) from
rdata1_id_fwd/rdata2_id_fwd entirely -- an early-resolved branch no
longer ever consumes a same-cycle-fresh EX-stage ALU result, only
MEM/WB-stage values (at least one cycle old, already proven cheap to
forward). The load-specific stall that used to catch only the
EX-stage-load case (stall_branch_on_ex_load) is now
stall_branch_on_ex_producer -- widened to catch ANY EX-stage producer
feeding a branch's operand, not just a load one. This reuses the
identical stall/hold plumbing (pc_next mux, imem_pipelined's hold_i,
pc_id gating) completely unchanged -- only the trigger condition
widened and one forwarding path removed, not new mechanism.

**This trades cycles for clock speed, measured both ways rather than
assumed.** riscv-arch-test: unchanged, 39/44 both before and after,
identical failure set (the 5 Misalign tests). CoreMark on
core_pipelined.sv: still fully correct (err=0, all CRCs match) but
957817 -> 1041587 cycles (+8.8%) -- the wider stall now also catches
the much more common "ALU result -> immediate branch" pattern (e.g. a
loop counter increment immediately followed by its own exit check),
not just the rarer load-then-use-then-branch chain. CoreMark/MHz:
1.044041 -> 0.960073, a real drop, not hidden.

**Whether that tradeoff is worth it is an Fmax question, not a
cycle-count question -- checked both, not assumed.** Full place &
route, same xc7a35tcsg324-1, same 64KB dmem: **WNS improved from
-9.329ns to -4.400ns at the 100MHz constraint -- Fmax ~51.7MHz ->
~69.4MHz (+34%)**. Resource cost: negligible (2393 -> 2373 LUT,
1588 FF unchanged, 16.5 BRAM tiles unchanged) -- this was a timing
fix, not a resource one. Net real-world throughput (CoreMark/MHz x
Fmax, the actual wall-clock metric, not either number alone):
**54.0 -> 66.7 CoreMark/sec, a genuine +23.5% improvement** -- the
Fmax gain more than offsets the cycle-count cost.

Still behind core.sv's own ~103.3 CoreMark/sec (1.218233 CoreMark/MHz
x ~84.8MHz) -- this fix is real, measured progress, not a claim that
the pipeline now beats single-cycle. The new critical path (checked,
not assumed clean): `u_core/u_imem/instr_o_reg` (imem's own registered
read) straight into decode/branch-comparison/redirect logic, landing
on the PC register -- WNS=-4.391ns. This is a more fundamental
bottleneck than the one just fixed (an instruction has to be decoded
before its branch can resolve at all) and a reasonable, well-justified
stopping point for this round -- flagged here as the next open item
rather than chased further without a fresh scoping conversation.

## 2026-10-20/21 — Phase 3: first full-core ASIC run, end to end (RTL to GDSII)

First time the complete `core.sv` (single-cycle -- still the performance
leader over core_pipelined.sv per the 2026-10-18 CoreMark/sec comparison,
66.7 vs 103.3, so this is the data-driven choice, not an assumption)
has been run through the full OpenLane/OpenROAD sky130 flow, not just
individual submodules (alu, regfile, dmem_sram) as before. Took several
real debugging rounds, each with a genuine root cause, not guesswork.

**Setup**: `asic/core/config.json` + a new, minimal `rtl/asic_core_top.sv`
wrapper (same role `fpga_top.sv` plays for the FPGA side) fixing
core.sv's parameters (`USE_SRAM_DMEM=1`, `INIT_FILE` to an absolute
path) in RTL rather than via OpenLane's `SYNTH_PARAMETERS` -- that
route hit a real wall: Yosys's `chparam` needs a string-typed
parameter's value already quoted as a Verilog string literal, and a
bare path confused it ("ERROR: Can't decode value '...'!"). A wrapper
sidesteps the whole class of problem, same reasoning fpga_top.sv
already established.

**Real bugs found and fixed getting from "boots" to "finishes clean"**:

1. **Die area mismatch, found via actual reported utilization, not
   guessed.** An initial 1200x1200um guess left the design at
   `design__instance__utilization__stdcell: 0.0512` against a 0.3
   target -- a huge, badly-conditioned gap for OpenROAD's Nesterov
   placer to work with, visible as the placer consuming 14.9GB of a
   16GB-capped WSL2 VM and swapping heavily (this, not WSL2 itself, is
   what was destabilizing sessions -- confirmed by checking actual
   memory/swap numbers, not assumed). Recomputed from the real macro +
   stdcell area (231,400 um² total) against the 0.3 density target ->
   810,000 um² needed -> resized to 900x900um. Final utilization came in
   at 0.315 -- on target.

2. **`PL_TIME_DRIVEN`/`PL_ROUTABILITY_DRIVEN` both default to `true`**
   in OpenLane's `OpenROAD.GlobalPlacement` step -- expensive,
   STA/resizer-integrated placement modes. Disabled both for this
   first baseline run (no `PNR_SDC_FILE`/`SIGNOFF_SDC_FILE` configured
   either, so the generic fallback SDC compounds the cost of leaving
   these on). This, combined with fix #1, got global placement itself
   from never finishing to finishing normally.

3. **A second, separate memory blowup, same symptom (RAM climbing
   toward the system cap, confirmed via `ps`/`free`, not assumed) at a
   later stage: `OpenROAD.RepairDesignPostGPL`.** Two real, independent
   causes found by reading the actual tool defaults, not guessing:
   - `STA_CORNERS` defaults to 9 corners (nom/min/max x tt/ss/ff) for
     sky130, but only one liberty file was ever provided for the SRAM
     macro (`..._TT_1p8V_25C.lib`) -- 8 of 9 corners had no real timing
     data for the macro at all. Scoped to the single real corner
     (`nom_tt_025C_1v80`).
   - `MAX_TRANSITION_CONSTRAINT: 0.1` had been copied verbatim from
     `asic/dmem_sram/config.json` (a far smaller design) without
     reconsidering it for a much bigger one. OpenLane's own default,
     if left unset, is 10% of the clock period (2.5ns here) unless the
     PDK's own cap is lower -- 25x looser than the inherited 0.1ns.
     Removed the override entirely rather than guessing a better
     number; a resizer fighting an unrealistic slew constraint across
     a bigger netlist is the most likely explanation for runaway
     buffer insertion and the matching runaway memory growth.
   Both fixes applied together; the flow completed cleanly afterward
   with memory staying flat and well under the system cap the whole
   way through synthesis, placement, CTS, routing, and GDS streamout.

**Final result: "Flow complete."** Real numbers, not estimated:

| Metric | Value |
|---|---|
| Die area | 900 x 900 um (0.81 mm²) |
| Core area | 778,377 um² |
| Instance area (macro + stdcell) | 245,112 um² (macro 190,713 / stdcell 54,400) |
| Utilization | 31.5% overall, 9.3% stdcell-only |
| Setup/Hold WNS/TNS | 0 / 0 (all four) -- clean timing closure at 25ns (40MHz) |
| LVS | 0 device/net/pin/property differences -- fully clean |
| Routing DRC (router-level) | 0 (converged from 2602 -> 0 over 6 iterations) |
| Power (total/internal/switching/leakage) | 4.54mW / 3.16mW / 1.36mW / 0.019mW |
| Antenna | 13 net + 14 pin violations (272 diodes auto-inserted, didn't fully resolve) |
| Magic DRC | 2,832,096 "errors" -- see below, not treated as real |
| KLayout DRC | 0 |

**The Magic-vs-KLayout DRC discrepancy was investigated, not waved
away.** All 2.8M Magic violations are the same rule
("Local interconnect spacing < 0.17um (li.3)"), and the actual
coordinates repeat in a tight, periodic pattern (same narrow Y-band,
evenly-spaced X positions) -- the signature of a systematic rule-file/
layer-mapping issue, not millions of independent real spacing
violations. The router's OWN DRC check (a different, more specific
checker that runs during routing itself) converged cleanly to 0, and
KLayout -- an entirely independent DRC implementation checking the
identical GDS -- found none at all. Most likely explanation: Magic's
tech file doesn't fully agree with how the SRAM macro's `li`
(local interconnect) layer was generated by whatever flow produced the
macro's own GDS, a known class of issue when a custom/blackbox macro
isn't natively understood by every tool in the chain the same way. Not
resolved, but not treated as 2.8 million real violations either --
flagged honestly, same discipline as the dmem_sram antenna violations
entry.

**Antenna violations are expected, not a new surprise**: CLAUDE.md
already documents 2 antenna violations on dmem_sram alone, "understood
but not yet resolved." 13 net + 14 pin violations on the full core is a
reasonable scale-up, not a new class of problem -- same open item, now
bigger.

**Against the efabless ChipIgnite budget** (10mm² project area, per
CLAUDE.md's ASIC Exploration section): 0.81mm² used -- comfortable
headroom, though this is core.sv alone with a 1KB dmem_sram macro, a
minimal baseline, not a claim the full eventual design (larger
memory, GEMM accelerator, etc.) would fit the same way.

**Scope note, stated plainly**: this is a first, successful baseline
-- clean timing and clean LVS are real, meaningful results. It is
not a tapeout-ready signoff. Antenna violations and the Magic DRC
question remain open, same "pipeclean exercise, not a tapeout" framing
already established for the submodule-level runs.

## 2026-10-22 — Correctness gate: riscv-tests formally retired, riscv-arch-test is the sole standard

Decision point flagged as open since 2026-10-18 (Phase 0 of that
session's work) is now resolved: **riscv-tests will not be pursued.**
Implementing Zicsr/privilege/trap support purely to satisfy
riscv-tests' own test harness, with no other architectural driver for
that work right now, isn't a good use of scope -- the suite needs CSRs
this core has no other reason to implement yet. riscv-arch-test (39/44,
see the 2026-10-18 entry for exactly why those 5 and not more) is the
sole correctness standard going forward, updated directly in CLAUDE.md's
own Correctness Gate section rather than left as a stale "still open"
note.

This isn't a door closed forever: if Zicsr/trap support is ever added
for a real reason (an actual exception handler, a peripheral needing
interrupts), riscv-tests passing falls out of that work for free. It's
just not a goal worth pursuing on its own.

## 2026-10-22 — core_pipelined.sv Fmax, round 2: removing a redundant WB-forward check

Continuing the critical-path work from 2026-10-18 (Phase 2): the
remaining bottleneck identified then was `u_imem/instr_o_reg` (imem's
registered read) feeding straight into decode/branch-comparison/
redirect logic, landing on the PC register -- WNS=-4.391ns. Picking
this back up found a real, verifiable simplification without needing
new synthesis data first.

**The finding**: `rdata1_id_fwd`/`rdata2_id_fwd` (the branch
comparator's own forwarding mux) had an explicit WB-stage check
(`reg_we_wb && rd_wb==rs1/rs2 ? wdata_wb : rdata1_id`) that was fully
redundant with `u_regfile`'s own `BYPASS_EN=1` -- the regfile already
makes `rdata1_id`/`rdata2_id` equal `wdata_wb` under the exact same
condition, one level earlier. The mux was checking the identical
condition a second time, in series, after the regfile had already
resolved it -- two comparator+mux stages computing the same thing
back to back, pure wasted depth for this specific consumer.

**Why this is safe, verified by checking every consumer, not assumed**:
`rdata1_id`/`rdata2_id` are used in exactly two places -- this
forwarding mux (where the redundancy lives) and `rdata1_ex/rdata2_ex
<= rdata1_id/rdata2_id` (the ID/EX capture register feeding the main
ALU). BYPASS_EN's own header documents a real bug it alone fixes for
that second path (a producer whose WB-stage value has nothing else
left to forward from by the time a 3-instructions-apart consumer
needs it) -- so BYPASS_EN itself stays on, unchanged. The fix here is
narrower: remove the mux's own duplicate copy of the same check,
since whatever BYPASS_EN already resolved into rdata1_id/rdata2_id is
exactly what falling through to them produces anyway. Not the same
change as disabling BYPASS_EN (which would have been wrong -- it would
have broken the main ALU's own operand correctness).

**Verified, not assumed**: full hand-written regression (16
testbenches) passes. riscv-arch-test: 39/44, identical cycle counts to
before this change on every test (1186/1190/1156/1238/1177 cycles on
the 5 Misalign tests, unchanged). CoreMark: identical cycle count
(1041587) and CoreMark/MHz (0.960073), err=0. This is exactly the
expected signature of a pure combinational simplification -- zero
behavioral or cycle-count change, confirming it doesn't alter *when*
anything happens, only how much logic sits in the way of getting
there in time.

**Real Fmax impact not yet measured -- blocked, not skipped.** The
Vivado license expired for a concrete, understood reason: it's
node-locked to the WSL2 virtual network adapter's MAC address, which
changed after this session's WSL1/WSL2 switching and reboots (flagged
as a known risk back when the license was first set up on 2026-10-18).
Confirmed via `lmutil lmhostid` showing none of the current host IDs
match the license file's `HOSTID=00155dd3ec86`. Needs the user to
regenerate a new node-locked license through their Xilinx account
using a current host ID -- same process as before, just a repeat of
the same MAC-instability caveat actually happening. Not re-synthesizing
until that's resolved; this entry documents a correctness-verified,
timing-impact-pending change, not a confirmed Fmax win.

**A further, bigger candidate found but deliberately not pursued yet**:
`u_alu_id` (the early-branch comparator) reuses the full, general
`alu.sv` module -- a 10-way case statement (ADD/SUB/AND/OR/XOR/SLL/
SRL/SRA/SLT/SLTU) -- even though decoder.sv guarantees `alu_op_id` is
always SUB, SLT, or SLTU whenever `branch_id=1` (the only time this
particular ALU instance's result is ever consumed). A synthesis tool
can't prove that cross-signal correlation on its own, so it almost
certainly builds the full 10-way mux here regardless. A dedicated,
narrower 3-operation comparator could plausibly shorten this part of
the chain further -- but this is real evidence from code inspection,
not synthesis data, and the earlier lesson from this exact investigation
(2026-10-18) was that guessing at fixes without real timing numbers to
confirm them is how effort gets wasted. Flagged here as the next thing
to evaluate once Vivado access is back, not implemented speculatively.

## 2026-10-22 (cont'd) — Round 2 fix measured: real, modest, confirmed gain

License renewed (regenerated via the Xilinx portal using the current
WSL2 virtual adapter's new MAC -- same process as 2026-10-18, just
actually needed this time). Re-synthesized fpga_top_pipelined with the
redundant-WB-check fix in place.

**Real result**: WNS improved -4.400ns -> -3.980ns. Fmax
~69.44MHz -> ~71.53MHz (+3.0%). CoreMark/sec (CoreMark/MHz x Fmax,
CoreMark/MHz itself unchanged at 0.960073 since this was a pure
timing fix): 66.7 -> 68.7 (+3.0%). LUT also dropped slightly,
2373 -> 2267 (-4.5%) -- a real area win alongside the timing one,
consistent with removing genuinely redundant logic rather than just
moving it elsewhere. Smaller than round 1's +34%/+23.5% (expected --
round 1 removed an entire forwarding path; this removed one
comparator stage), but real and confirmed, not assumed.

**The new critical path data changes the next-step calculus.** Logic
levels dropped substantially, 23 -> 13 (LUT3=1 LUT5=3 LUT6=7
MUXF7=1 MUXF8=1 -- the MUXF7/MUXF8 pair here is u_regfile's own 32:1
read mux, confirmed by the netlist resource names, exactly the
structural contributor reasoned about earlier today). But the path's
own delay breakdown has shifted: **route delay is now 68% of the
13.814ns total (9.456ns), logic delay only 31.5% (4.358ns)** -- up
from roughly even before. Route-dominated means the remaining
bottleneck is increasingly about physical distance between cells
(Vivado's own placement), not logic depth. The ALU-narrowing idea
flagged earlier today (u_alu_id reusing the full 10-op ALU instead of
a dedicated 3-op comparator) would shave MORE logic levels, but with
route delay already dominant, the real payoff from doing that is
likely smaller than round 1 or round 2's own gains -- diminishing
returns on the logic-depth axis specifically. Not pursued further
this round for that reason, not because it's wrong -- it's an
honest, data-informed call to stop chasing logic levels and let
placement/floorplanning be the next thing considered instead, if
this is revisited.

core_pipelined.sv's real-world throughput is now 68.7 CoreMark/sec --
still 66.5% of core.sv's own ~103.3, real progress across both
rounds (54.0 -> 66.7 -> 68.7) but not yet a win over single-cycle.

## 2026-10-22 (cont'd) — Tested, measured, and reverted: moving branches to EX was worse, not better

Prompted by a direct, correct observation: a pipelined design should
outperform single-cycle, and it wasn't (core_pipelined.sv's Fmax, even
after two rounds of real fixes, stayed below core.sv's ~84.8MHz --
backwards from what pipelining is supposed to buy). Root-caused this
as early branch resolution (deciding branches in ID) concentrating
nearly as much combinational work into one stage as core.sv's entire
single-cycle datapath does in one cycle. Hypothesis: move branches to
resolve in EX instead, exactly like JAL/JALR already do, removing the
whole early-resolution subsystem (dedicated ID-stage ALU, ID-stage
forwarding mux, stall_branch_on_ex_producer) rather than continuing to
trim it piece by piece.

**Implemented, fully correctness-verified** (full regression passes;
riscv-arch-test holds at 39/44, same 5 expected failures; CoreMark CRCs
match, err=0) **then measured via real Vivado place & route -- and the
hypothesis was wrong.** WNS got worse, not better: -3.980ns (round 2)
-> -4.933ns. Fmax 71.53MHz -> 66.97MHz. Combined with CoreMark/MHz
also dropping (0.960073 -> 0.932457, the honest cost of the extra
bubble on every taken branch), real throughput went backwards:
CoreMark/sec 68.67 -> 62.44. Reverted via `git checkout --
rtl/core_pipelined.sv` back to round 2's committed state
(commit b380be0) -- nothing from this experiment is in the history
beyond this note.

**Why it was wrong, found by reading the actual critical path, not
guessed**: the new critical path ran a load instruction's value
through dmem's own BRAM read, through the EX-stage forward mux
(rdata1_ex_fwd/rdata2_ex_fwd), through u_alu's branch comparison,
through flush, through a second 32-bit add (pc_redirect_target_ex),
straight into the PC register -- 26 logic levels, 13 CARRY4 segments,
two ripple-carry operations serialized with no register boundary
between them. The real insight: a branch's result drives the PC
*the same cycle*, with zero slack, unlike any other EX-stage ALU
consumer (R-type, etc.), which has an entire extra stage (MEM) before
anything downstream needs its value. stall_branch_on_ex_producer (the
mechanism built in round 1, carried into round 2) existed precisely to
prevent a same-cycle-fresh producer from ever reaching that
uniquely latency-sensitive path -- removing it on the theory that
stage 3a's ordinary EX-stage forwarding was "already proven sufficient"
missed that stage 3a's forwarding was proven sufficient for consumers
with a full stage of slack, not for a consumer wired straight to the
PC. The bug wasn't which stage branches resolve in; it's that a
branch needs the stall regardless of stage, and ID's version of it
already had that covered.

**Where this leaves things**: round 2 (committed, b380be0) is the best
verified configuration so far -- 68.67 CoreMark/sec, 66.5% of core.sv's
~103.3. Its own critical path (measured in the round 2 entry above) is
already 68% route-delay-dominated with only 13 logic levels, suggesting
it's closer to a structural floor for this architecture than more
logic-trimming can move. Closing the remaining gap to single-cycle
would need a different kind of change -- floorplanning/placement
directives, or a deeper restructure (e.g. splitting ID into two
pipeline stages to keep the one-bubble branch-resolution benefit
without cramming fetch+decode+compare+redirect into a single cycle) --
not more removal of redundant logic, which both this and the prior two
rounds have likely exhausted. Not pursued further this session without
real data to guide which of those is worth the added risk.

## 2026-10-22 (cont'd) — Static branch prediction: a real IPC fix, with a real bug found and fixed along the way

Direct follow-up to a correct, pointed observation: IPC (instructions
per real cycle, not CoreMark/MHz's cycle-count-only view) is the
metric that actually matters here, and it needed to be better before
anything else was worth spending effort on.

**First, the comparison itself was wrong and got corrected.** core.sv's
retired_o = !load_stall (true for every completed instruction);
core_pipelined.sv's = reg_we_wb (excludes branches/stores/fence) --
apples to oranges. Using the bubble/stall instrumentation added this
session, the pipeline's real instruction count (cycles - bubble_cycles
- stall_cycles = 1,041,587 - 179,934 - 97,309 = 764,344) matched
core.sv's own retired count (764,342) almost exactly, confirming both
cores execute the identical architectural trace, as they must. True
IPC: core.sv 0.931, core_pipelined.sv (round 2, before this change)
0.734 -- a real but smaller gap than the uncorrected numbers showed.
26.6% of all cycles were pure overhead (17.3% bubble + 9.3% stall),
81% of it attributable to branches (every taken branch paid a bubble
unconditionally, and any branch whose operand was still in EX paid a
stall, regardless of how predictable it actually was).

**Validated the fix cheaply before committing to it**: added read-only
instrumentation checking "backward branch (negative B-type offset)
predicts taken" against CoreMark's own real branch outcomes BEFORE
writing any RTL -- 75.0% accuracy on CoreMark's real (non-wrong-path)
branches. Confirmed this was worth pursuing (eliminating the stall
entirely plus a net bubble reduction) before touching the pipeline.

**Implemented**: predict_taken_id (ID stage, branch_id && imm_id[31])
redirects fetch immediately on decode -- no operand needed, so no
stall at all (stall_branch_on_ex_producer removed entirely, not
replaced). The branch flows through to EX like any other instruction
and is VERIFIED there using the already-proven EX-stage forwarding
(rdata1_ex_fwd/rdata2_ex_fwd) and the main ALU every other EX-stage
consumer uses -- mispredict_ex is the only new combinational check,
feeding the existing flush/flush_d mechanism (same 2-cycle cost
JAL/JALR already pay, now paid only on an actual misprediction
instead of unconditionally on every taken branch).

**A real bug found and fixed via riscv-arch-test, not assumed away**:
first implementation hung (TIMEOUT) on every branch test. Root cause,
found via cycle-by-cycle tracing against the test's own objdump: even
a CORRECTLY predicted taken branch has exactly one wrong-path
instruction already in flight -- whatever pc+4 fetched the same cycle
the branch was still being decoded, before the speculative redirect
could take effect the following cycle. Nothing was squashing it.
Concretely: `failedtest_hex_to_str_loop`'s own backward branch
(`bne x13,x0,bfd8`) predicted-and-redirected correctly, but the
instruction at its never-taken fall-through (`addi x13,x0,10`) still
executed anyway and overwrote the loop's own counter, hanging forever.
Fixed by adding predict_redirect_id_d (one-cycle-delayed copy of the
ID-stage speculative-redirect condition, registered the same way
flush_d already is) to the ID/EX bubble condition -- exactly round 2's
own one-bubble pattern for ID-resolved redirects, just renamed. Also
caught and fixed a second, smaller bug in the same sitting: the
predicted-not-taken case had been special-cased to pc_id+4, which
equals the CURRENT pc under normal operation (pc_id lags pc by exactly
one stage) -- silently freezing fetch instead of advancing it. Fixed
by not special-casing the not-taken case at all; plain pc+4 already
does the right thing.

**Fully re-verified after both fixes**: full regression passes,
riscv-arch-test back to 39/44 (same 5 expected Misalign failures, zero
timeouts), CoreMark CRCs match (err=0).

**Real, measured result**: CoreMark/MHz 0.960073 -> 0.987515 (+2.9%).
True IPC 0.734 -> 0.755. Smaller than an earlier, pre-bug-fix estimate
of ~1.09 suggested -- that estimate missed that even a correctly
predicted taken branch still costs one bubble cycle (93,163 of
CoreMark's branches are exactly this case), not zero. Breakdown:
jal_jalr_events=25,888 (2 bubbles each), mispredict_events=51,680 (2
bubbles each, matching the ~25% misprediction rate the 75% accuracy
predicted), predict_taken_correct_events=93,163 (1 bubble each) --
predicted_bubble_cycles from these three counts (248,299) matches the
directly measured bubble_cycles exactly, confirming the new
architecture's cost model is fully understood, not just hoped to be.

Still below core.sv's own 1.218233 (81.1% of it, up from round 2's
78.8%) -- real progress, not yet a win. The 75% predictor accuracy is
now the clear limiting factor: a better (e.g. dynamic, PC-indexed)
predictor is the obvious next lever if this is pursued further, now
that the static baseline and its real cost model are solidly measured
and verified.

## 2026-10-22 (cont'd) — Tested and reverted: dynamic branch prediction underperformed static

Direct follow-up, continuing the IPC work: with the static predictor's
75.0% accuracy identified as the limiting factor, tried a dynamic
256-entry x 2-bit saturating-counter table (the classic Smith
predictor, indexed by PC[9:2]), replacing the static backward=taken
heuristic. Correctness was never in question (same flush/flush_d/
predict_redirect_id_d recovery mechanism, independent of prediction
quality) -- but real, measured CoreMark cycle counts told a different
story than "more accurate predictor = fewer cycles."

**First variant (predict taken on counter MSB, the standard >=50%-
confidence threshold)**: CoreMark/MHz 0.987515 -> 0.981621 -- worse,
despite mispredict_events actually dropping (51,680 -> 46,856).
**Second variant (require the counter's single strongest state,
2'b11, before predicting taken)**: 0.979683 -- worse again,
mispredict_events rising to 57,405.

**Why, worked out from the pipeline's own cost structure, not
guessed**: predicting NOT-taken costs 0 bubble cycles when correct
(fetch was already on the right path); predicting TAKEN costs 1 even
when correct (the inherent ID-stage speculative-redirect wrong-path
fetch -- see predict_redirect_id's own declaration); a misprediction
costs 2 either way. For a branch taken with probability p, expected
cost is 2p predicting not-taken vs. p+2(1-p) predicting taken --
breakeven at p=2/3, not the 50% threshold a plain 2-bit counter's MSB
implicitly uses. The standard predictor is accuracy-optimal, not
cost-optimal, for this specific asymmetric cost structure -- and
raising the threshold to try to fix that (second variant) made
mispredictions worse instead, confirming the problem isn't just
threshold tuning: CoreMark's branches are dominated by loop back-edges
the static heuristic already catches almost perfectly (backward ==
taken, true for every iteration but a loop's last), so a dynamic
table's own aliasing (256 entries, no tags) and per-branch training
cost added overhead without a matching accuracy win big enough to
offset it, for this specific workload's branch mix.

Reverted via `git checkout -- rtl/core_pipelined.sv` back to the
static predictor (committed 55ceeeb) -- no trace of either dynamic
variant in the RTL, only this record of what was tried and why it
didn't work, same discipline as the earlier EX-resolution experiment.
Static predictor's 0.987515 CoreMark/MHz / 0.755 true IPC remains the
best verified configuration. A tagged, higher-order (e.g. 2-level
correlating) predictor, or a hybrid that falls back to the static
heuristic's own cost-aware bias, might still do better -- but neither
has real data behind it yet, and this workload's heavy loop-back-edge
skew may mean there just isn't much headroom left for a smarter
predictor to capture here.

## 2026-10-22 (cont'd) — JAL early redirect: CoreMark/MHz crosses 1.0 for the first time

Direct follow-up, continuing the IPC work after the dynamic-predictor
experiment was reverted: broke down the static predictor's own
248,299 bubble cycles by source (jal_jalr_events=25,888 x 2=51,776;
mispredict_events=51,680 x 2=103,360; predict_taken_correct_events=
93,163 x 1=93,163) to find the next real lever instead of guessing.
JAL/JALR's combined 51,776 cycles split almost evenly (jal=14,003,
jalr=11,885) -- and unlike a branch or JALR, JAL's target (pc+imm)
needs no operand at all and is unconditionally taken, so it can get
the exact same free early-ID redirect a correctly-predicted branch
does, at zero misprediction risk (there's nothing to get wrong).

Implemented: predict_redirect_id (ID stage) now fires on jal_id alone
(unconditional, no prediction needed) as well as a predicted-taken
branch, reusing the identical mechanism -- same target formula
(pc_id+imm_id, already proven correct for branches), same
predict_redirect_id_d one-bubble-cycle protection. flush (EX stage)
no longer includes jal_ex -- JAL never reaches EX-stage resolution at
all any more, only JALR and a genuine branch misprediction do.
pc_redirect_target_ex's own JAL fallback case became dead code once
jal_ex left flush's condition and was removed (the only remaining
flush source besides JALR is mispredict_ex). jal_ex/jal_mem/jal_wb
still flow through unchanged for JAL's own register write (pc+4 to
rd) -- only the control-flow redirect path changed, not the
data/writeback path.

Fully re-verified: full regression passes, riscv-arch-test 39/44 (same
5 expected failures, zero timeouts -- including the JAL-specific
tests), CoreMark CRCs match (err=0).

**Real, measured result**: cycles 1,012,643 -> 998,640 (bubble_cycles
248,299 -> 234,296, exactly matching jal(1x)+jalr(2x)+mispredict(2x)+
predict_taken_correct(1x)'s predicted total, confirming the cost model
is fully understood). CoreMark/MHz 0.987515 -> 1.001362 -- **crosses
1.0 for the first time**. True IPC (real instruction count / cycles)
0.755 -> 0.765, now 82.2% of core.sv's own throughput (up from 81.1%).

JALR (11,885 events, still 2 cycles each = 23,770 cycles) remains the
next-largest single-source-not-yet-addressed item, but can't get the
same free treatment -- its target genuinely depends on rs1, which
JAL's doesn't. A return-address-stack predictor (specifically for the
common `jalr x0,0(x1)` / `ret` idiom, which is highly predictable in
practice) is the standard technique for this case, but is real new
scope, not a trivial extension of what JAL just got -- not pursued
this round.

## 2026-10-22 (cont'd) — Return-address stack: a real win on the `ret` idiom

Direct follow-up, continuing the IPC work after JAL's early redirect:
broke down JAL/JALR's remaining combined 51,776 bubble cycles by exact
source (jal=14,003 events x 1 cycle = 14,003; jalr=11,885 events x 2
cycles = 23,770 -- unchanged since JALR still resolved fully in EX,
unlike JAL) and measured (read-only instrumentation, before writing
any RTL) how much of JALR was the standard `ret` idiom specifically:
96.4% (11,456/11,885), with call counts (jal rd=x1: 11,034; jalr
rd=x1: 424; total 11,458) nearly balancing return counts -- strong
evidence of well-nested, non-runaway-recursive call/return behavior, a
good sign for a small hardware stack.

**Implemented**: an 8-entry x 32-bit return-address stack (ID stage).
A call (JAL or JALR with rd=x1) pushes its own return address; a real
return (JALR rd=x0 rs1=x1) pops, both gated by EX-stage signals
(already proven bubble-safe, same as branch_ex/jal_ex/jalr_ex) so the
stack's own contents can never be corrupted by a wrong-path
instruction. A JALR decoded as the `ret` pattern (ras_predict_id) gets
the identical early-ID speculative redirect JAL and a predicted-taken
branch already use, targeting the stack's own peeked value instead of
pc_id+imm_id (JALR's target isn't pc-relative). Verified in EX the
same way a branch is: ras_mispredict_ex compares the real target
(alu_result_ex, already computed for every JALR regardless of
prediction) against the carried ras_target_ex, feeding the existing
flush/flush_d mechanism only on an actual misprediction. A JALR that
isn't the `ret` pattern (a computed jump, e.g. a switch table) is
completely unaffected -- still resolves fully in EX, same 2-cycle cost
as always.

Fully re-verified: full regression passes, riscv-arch-test 39/44 (same
5 expected failures, zero timeouts -- confirming the RAS doesn't break
riscv-arch-test's own, much simpler, non-nested call patterns either),
CoreMark CRCs match (err=0).

**Real, measured result**: cycles 998,640 -> 987,185 (bubble_cycles
234,296 -> 222,841, exactly matching the updated cost model: 1*jal +
1*ras_correct + 2*(jalr-ras_correct) + 2*mispredict +
1*predict_taken_correct). RAS accuracy on CoreMark: 11,455/11,456
correctly predicted (99.99%, essentially perfect -- the single miss is
almost certainly the very first call/return pair, before the stack has
anything meaningful in it). CoreMark/MHz 1.001362 -> 1.012981 (+1.2%).
True IPC 0.765 -> 0.774, now 83.2% of core.sv's own throughput (up
from 82.2%).

Cumulative picture across this session's IPC work: 0.960073 (round 2
baseline) -> 0.987515 (static branch predictor) -> 1.001362 (+ JAL
early redirect) -> 1.012981 (+ RAS) -- real, each-step-measured
progress, with two honestly-reverted dead ends (EX-stage branch
resolution, dynamic 2-bit predictor) documented alongside the wins.

Remaining overhead, in order of size: mispredicted branches (103,360
cycles -- already shown not to improve with a dynamic predictor for
this workload's branch mix); correctly-predicted-taken branches
(93,163 cycles -- structural, the inherent one-cycle cost of any
early redirect in this pipeline shape, not fixable without a deeper
restructure like a fetch-stage BTB); the remaining non-ret JALR/RAS-
miss cost (~24,700 cycles). None of these have a validated, low-risk
next step the way JAL and the RAS did -- further gains here would need
either a fetch-time target cache (a bigger, riskier structural change)
or accepting this as close to a practical ceiling for prediction alone
on this specific workload.

## 2026-10-22 (cont'd) — Real FPGA + ASIC impact of this session's IPC work

Direct follow-up to "are all these changes on the pipelined design? If
so, we need to do a run on fpga and asic and understand impact." All
of this session's branch-prediction/JAL/RAS work is in
core_pipelined.sv only; core.sv is untouched throughout (explicit
design principle). Re-ran both flows to find the real hardware cost
of the cycle-count wins, not just trust simulation.

**FPGA (Vivado, fresh synthesis+PnR on the current RTL)**: a genuine
area win and a real Fmax cost.
- LUTs: 2267 (round 2 baseline) -> 1790 (-21%) -- removing the old
  early-ID-resolution machinery (second ALU, dedicated forwarding mux,
  stall logic) outweighed everything the predictor/JAL redirect/RAS
  added.
- WNS: -3.980ns -> -5.289ns. Fmax ~71.53MHz -> ~65.41MHz (-8.6%). New
  critical path: a load's value through forwarding into the main ALU,
  into the now-wider flush condition (checking JALR/RAS-mispredict/
  branch-mispredict together) -- more logic now feeds the bubble/flush
  mechanism gating many pipeline registers' CE pins.
- Net, real-world metric (CoreMark/sec = CoreMark/MHz x Fmax): 68.67
  (round 2) -> 66.26 (now), a **-3.5% regression** despite CoreMark/MHz
  itself improving +5.5% (0.960073 -> 1.012981). This is the honest
  answer to "does the IPC work actually help on real hardware": not
  yet, on FPGA, without a dedicated Fmax pass -- round 2 itself only
  reached 71.5MHz after two rounds of targeted critical-path fixes,
  and this new logic hasn't had that treatment at all yet.

**ASIC (OpenLane/sky130, core_pipelined's first-ever run)**: needed
USE_SRAM_DMEM support added to core_pipelined.sv first (it only ever
instantiated dmem.sv's flip-flop array before) -- without it, dmem
would explode into standard cells instead of mapping to the same
dense SRAM macro core.sv's own run uses, dominating any area
comparison with noise instead of signal. Added mirroring core.sv's
exact generate-if structure; verified safe before trusting any
numbers built on it: confirmed dmem_sram.sv's external timing contract
is identical to dmem.sv's (both settle exactly one cycle after the
address is presented -- core.sv's own tb_core_loadstore_sram.sv proves
this), so the pipeline's MEM stage needed zero timing changes. A new
tb_core_pipelined_loadstore_sram.sv confirms the SRAM path itself
works correctly end to end for the pipeline too, not just that the
unaffected default path still passes.

core.sv's own ASIC run closed cleanly at CLOCK_PERIOD=25 (40MHz).
core_pipelined did NOT close at that same target (WNS=-1.664ns) --
same Fmax-regression story as FPGA, now confirmed on sky130 too, not
just the Xilinx toolchain. Found the real margin needed by measurement
rather than guessing: 25ns (WNS=-1.664ns) -> 28ns (WNS=-0.164ns, very
close) -> 29ns (WNS=0, TNS=0, clean). core_pipelined's real ASIC
baseline is CLOCK_PERIOD=29 (~34.5MHz), not 25 -- a real, measured 29%
slower clock than core.sv needs for the same clean-closure bar.

Real comparison (same die area, same SRAM macro, both clean closure):

| Metric                  | core.sv (25ns/40MHz) | core_pipelined (29ns/34.5MHz) |
|--------------------------|----------------------|-------------------------------|
| Stdcell area             | 54,399.7 um^2        | 93,586 um^2 (+72%)            |
| Macro area               | 190,713 um^2         | 190,713 um^2 (identical)      |
| Utilization              | 31.5%                | 36.5%                         |
| Power (total)            | 4.54mW               | 6.80mW (+50%)                 |
| Setup WNS/TNS            | 0 / 0                | 0 / 0 (both clean)            |
| LVS errors               | 0                    | 0                             |
| Antenna violations       | 13 nets / 14 pins    | 27 nets / 33 pins             |
| Antenna diodes inserted  | 272                  | 311                           |
| Magic DRC (known artifact) | 2,832,096          | 2,832,096 (identical)         |
| KLayout/route DRC        | 0 / 0                | 0 / 0                         |

The stdcell area and power increases are genuinely structural (a
5-stage pipeline has real extra pipeline registers and control logic
a single-cycle core doesn't) -- interesting that this doesn't track
the FPGA LUT comparison (where the pipelined core is now SMALLER):
FPGA flip-flops come "free" within a slice's own LUT/FF fabric, while
ASIC synthesizes every one as its own standard cell, so the two
metrics diverge for a design with more pipeline registers even when
its combinational logic shrank. Antenna violations roughly doubled
but are the same documented tool/macro-layer-mapping class of issue
this project already flagged for core.sv's own run, not a new,
qualitatively different problem. LVS and route/KLayout DRC are clean
on both, and the macro area is byte-for-byte identical, confirming
the comparison methodology itself is apples-to-apples.

**Honest bottom line**: this session's IPC work (static branch
predictor, JAL early redirect, RAS) is a real, verified win on cycle
count and a real, now-measured cost on both Fmax and ASIC area/power
-- CoreMark/sec on FPGA is currently worse, not better, than before
this work started. Whether that's a net win depends entirely on
whether a comparable Fmax-recovery pass (the same kind of work round
2 already proved possible, twice) can close most of the gap -- not yet
attempted for this architecture.

## 2026-10-23 — Fmax recovery pass: logic fix + retiming strategy, regression mostly closed

Direct follow-up to the real FPGA/ASIC impact finding (2026-10-22):
CoreMark/sec on FPGA had regressed -3.5% (68.67 -> 66.26) despite
CoreMark/MHz improving +5.5%, confirmed via a real critical-path
trace (load value -> forwarding -> ALU -> a newly-widened flush
condition -> many pipeline registers' CE pins). Same methodology as
round 1/round 2's own Fmax work: trace the real path, fix the
specific bottleneck, measure -- not guessed.

**Logic fix**: found and removed a real, provable redundancy in
ras_mispredict_ex (now ras_target_mismatch_ex) -- it independently
re-checked jalr_ex && ras_predict_ex inside its own definition, then
flush's outer expression checked them again. Confirmed redundant by
boolean algebra (the standard absorption identity: jalr_ex &&
(!ras_predict_ex || (jalr_ex && ras_predict_ex && M)) == jalr_ex &&
(!ras_predict_ex || M) for every input combination), fully
re-verified (regression, riscv-arch-test 39/44 identical cycle
counts, CoreMark CRCs match with identical cycle count, SRAM sanity
test passes). Real but small measured effect: logic levels 19 -> 18,
CARRY4 7 -> 5, WNS barely moved (-5.289ns -> -5.284ns) -- confirmed
route delay (61% of the path) now dominates over logic, the same
diminishing-returns signal round 2 already hit on this architecture.

**Retiming strategy** (fpga/vivado_synth.tcl, applied to
fpga_top_pipelined specifically): PerformanceOptimized synthesis +
Explore placement + AddRetime + ExploreWithAggressiveHoldFix physical
optimization + HigherDelayCost routing. Zero RTL risk -- retiming and
placement are tool-verified functionally equivalent optimizations,
not RTL changes, so no re-verification beyond the post-route timing
report itself is needed (unlike every RTL change this session, which
needed full regression/arch-test/CoreMark re-runs). Real, measured
result: WNS -5.284ns -> -4.838ns, Fmax ~65.4MHz -> ~67.4MHz (+3.0%),
logic levels 18 -> 14 (retiming moved logic across register
boundaries to rebalance the path), LUTs 1795 -> 1844 (+2.7%, a normal
retiming cost -- cell duplication/replication for better placement).

**Net result across both fixes**: CoreMark/sec 66.26 -> 68.27 --
within 0.6% of round 2's pre-regression baseline (68.67). This
session's full branch-prediction/JAL-redirect/RAS body of work is now
net-neutral on real FPGA hardware throughput (not a regression), while
keeping its real, measured IPC gains (CoreMark/MHz 0.960073 ->
1.012981, true IPC 0.734 -> 0.774) intact. The two fixes split the
gap roughly: the logic fix barely moved WNS on its own (route-dominated
diminishing returns), but the retiming strategy -- a different lever,
not more logic trimming -- recovered the bulk of it. fpga_top
(core.sv) intentionally keeps the plain default strategy; this hasn't
been measured or applied there, and core.sv's own established
reference numbers predate this entirely.

ASIC numbers (core_pipelined needing CLOCK_PERIOD=29 vs core.sv's 25,
+72% stdcell area, +50% power) were NOT re-measured against either
fix this round -- the logic fix alone is unlikely to move sky130
timing much given the same route-dominated signal, and the FPGA-side
retiming strategy has no direct sky130/OpenLane equivalent attempted
yet. Left as a known, flagged gap, not assumed resolved.

## 2026-10-23 (cont'd) — Registered redirect: biggest single Fmax win yet, now ahead of round 2's baseline

Direct follow-up to "don't stop till 200MHz" and the tight-constraint
sweep's #1 remaining finding: a load's value, forwarded through the
main ALU, fed `flush` -> `pc_next` -> the PC register's own D-pin
combinationally, all in the same cycle. 804 endpoints still failed at
a 200MHz constraint after the ID/EX register's data-field CE fix
(down from 1312), and the overwhelming majority of the worst ones
shared this exact source/destination pair.

**Fix**: register the EX-resolved redirect itself (flush_d/
pc_redirect_target_d, not the raw combinational flush/
pc_redirect_target_ex) before pc_next ever sees it. This breaks the
chain from alu_result_ex to the PC register within a single cycle --
the combinational chain only has to meet a register's own setup time
now, same as any other EX/MEM-register transit, not also reach the
PC register the same cycle.

**A real bug found and fixed before trusting this, not assumed away**:
the first version of this fix (flush_pending/flush_pending_d, both
registered) broke riscv-arch-test's own hand-written hazard tests --
"dead_a/dead_b/dead_c must be skipped" checks failed, showing the
wrong-path instruction's real value instead of 0. Root cause, found by
tracing cycle-by-cycle with concrete addresses, not guessed: delaying
the ACTUAL REDIRECT by one cycle (so pc_next reacts to flush_d, not
flush) delays when the corrected PC value reaches memory by one cycle
too -- extending the wrong-path window from the usual two instructions
to THREE. The first wrong-path instruction is already in ID the very
cycle flush itself fires, one cycle before flush_d even exists, so the
ID/EX bubble has to keep using the IMMEDIATE, undelayed flush (not a
delayed copy) to catch it -- only pc_next's own redirect needed
delaying, not the bubble. Fixed by adding flush_d2 (a third,
two-cycles-delayed term) to the bubble condition, keeping flush itself
(not flush_d) as the bubble's first term.

Fully re-verified after the fix: full regression passes (including
tb_core_pipelined_stage2, which had caught the bug), riscv-arch-test
39/44 (same 5 expected failures, cycle counts correctly UP slightly --
the honest cost of the extra misprediction cycle), CoreMark CRCs
match, SRAM sanity test passes. The bubble-cost model (3 cycles for a
genuine misprediction or unpredicted JALR, 1 for everything resolved
via the ID-stage speculative path) was confirmed to exactly match
measured bubble cycles (274,951 predicted vs 274,951 measured) once
the testbench's own instrumentation was updated to count flush_d2 too
-- it initially missed this and silently undercounted, a reminder that
instrumentation needs updating in lockstep with the RTL it measures.

**Real, measured result**: WNS -4.557ns -> -3.655ns. Fmax
~68.7MHz -> ~73.2MHz (FPGA, Arty A7, Vivado post-route) -- the single
biggest Fmax win this project has measured in one step. CoreMark/MHz
dropped to 0.962191 (from 1.012981, the honest IPC cost of 3-cycle
mispredicts). Net result against round 2's own pre-branch-prediction
baseline (71.53MHz / 0.960073 CoreMark/MHz / 68.67 CoreMark/sec):
Fmax +2.4%, CoreMark/sec +2.6% (70.46) -- **this entire branch-
prediction/JAL-redirect/RAS/Fmax-recovery body of work is now a
genuine net win on real FPGA hardware**, not just a cycle-count one.

Still a long way from 200MHz (73.2MHz measured). Continuing the same
measure-fix-verify cycle: re-running the tight 200MHz sweep next to
find what now dominates.

## 2026-10-24 — Load-use stall (stage 3e): the real fix for the dominant Fmax bottleneck

Direct continuation of 2026-10-23's work, after reverting the
predict_redirect_id gating fix for its net regression. User direction
("you are the expert... 200 MHz competitive chip... explore all
possibilities, do not give up") authorized pursuing a genuine
architectural change rather than further one-off logic tweaks.

Root cause, confirmed by reading the actual RTL (not guessed from
netlist naming): core_pipelined.sv's MEM-stage forwarding mux
(fwd_value_mem) had a load-value case (`mem_read_mem ? load_data_mem :
...`) implementing a 0-cycle load-use bypass -- a load's value,
forwarded from MEM straight into the immediately-following
instruction's EX-stage ALU operand, same cycle. This is the classic,
hardest-to-time load-use hazard in any pipelined CPU: dmem's own
registered-read clock-to-out delay (2.454ns of a 10ns budget,
confirmed from Vivado's report) had to complete, combinationally, in
the same cycle as the forwarding mux and the ALU -- and whatever that
ALU result fed (flush, dmem's own byte-write-enable decode for a
store, several ID/EX control registers' reset term) inherited the
whole chain. This is why the 2026-10-23 predict_redirect_id fix
regressed elsewhere: it only closed ONE of several destinations this
same root cause fed.

**The fix**: a targeted load-use stall (load_use_stall, ID stage) --
the one data-hazard condition this pipeline does need, despite stage
3a's "forwarding replaces stalling entirely." When the ID-stage
instruction's rs1/rs2 match the EX-stage instruction's rd AND that EX
instruction is a load, stall for exactly one cycle: freeze the PC,
hold imem_pipelined's own IF/ID latch via its existing (previously
unused) hold_i port, freeze pc_id, and bubble the ID/EX register. The
dependent instruction then enters EX one cycle later than it would
have, by which point the load has moved to WB -- picking up its value
via the EXISTING, unchanged WB-stage bypass (wdata_wb), which only
ever sees a value that's been stable in a register for a full cycle,
not one still settling out of a BRAM read.

This is a standard, well-precedented technique, not a novel
invention -- many simple pipelines (the original MIPS's own delay slot
among them) stall on load-use for exactly this reason. The actual Fmax
fix is removing fwd_value_mem's load-value branch entirely (confirmed
necessary, not just adding the stall: the long combinational path
would still be fully synthesized and timed even if the stall makes it
functionally unreachable).

Three subtle interactions found and handled by tracing cycle-by-cycle
state before implementing, not after:
1. predict_redirect_id (ID stage) needed an explicit `&& !load_use_stall`
   term -- without it, a stalled instruction that's also a predictable
   branch/JAL/RAS-ret would fire its own prediction while being held
   back; pc_next correctly ignores it that cycle (load_use_stall has
   priority), but predict_redirect_id_d would still latch a stale
   "redirect happened" one cycle later with nothing having actually
   redirected, wrongly bubbling the instruction the stall just finished
   waiting for.
2. imem_pipelined.sv already had a hold_i port (previously tied to
   1'b0, unused) with its own header comment explaining exactly why a
   frozen PC alone isn't sufficient: by the time the hazard is
   knowable (the dependent instruction isn't decoded yet one cycle
   earlier, when its own fetch address was being committed), the FETCH
   for the instruction after it is already in flight and would
   overwrite the stalled one in IF/ID the very next edge regardless of
   freezing the PC's further advancement. Wiring load_use_stall into
   hold_i (not just pc_next) was required, not optional.
3. pc_id (a separate register from instr_id, which imem_pipelined's
   own registered output already serves as) needed its own freeze
   condition for the same reason -- otherwise it would silently adopt
   the NEXT instruction's address while instr_id correctly stayed on
   the stalled one, corrupting that instruction's own pc-relative
   computations the cycle it's finally released.

Verified before trusting any of this, given this project's history of
missing exactly this kind of edge case: full regression (all 16
testbenches), riscv-arch-test 39/44 (same bar, same 5 expected
Misalign failures, cycle counts moved only slightly as expected),
CoreMark CRCs match (bit-identical final result) with cycle count
increasing by exactly the measured load_use_stall_events (20,650,
confirmed via updated testbench instrumentation), and a NEW dedicated
test (tb_core_pipelined_load_use_stall.sv, sim/progs/load_use_stall_test.hex)
specifically covering the two zero-gap hazard shapes no existing test
covered: a store using an immediately-preceding load's value as its
own address, a store using it as its own data, and a JALR using it as
its own target -- all three pass, including the JALR case (the exact
PC-register-reaching scenario this whole investigation started from).
tb_core_pipelined_stage2.sv's existing "load-use hazard" (ALU) and
"stall_taken" (branch) checks, confirmed via disassembly to be genuine
zero-gap cases, also pass unchanged.

**Real, measured result**: WNS -3.655ns -> -1.909ns, Fmax ~73.2MHz ->
~84.0MHz on the Arty A7-35T (+14.7% over the immediately-prior
baseline, +17.4% over round 2's original 71.53MHz). The critical path
is now a COMPLETELY different one (lui_mem_reg -> mem_read_ex_reg's
own reset pin, via fwd_value_mem's remaining non-load MEM-stage bypass
cases feeding flush) -- confirming the previous dominant family (PC
register, dmem's WEA) is genuinely gone, not just relocated by
coincidence. Real IPC cost: CoreMark/MHz 0.962 -> 0.943 (-2.0%,
20,650 stall cycles out of 1,059,945 total, 1.95%) -- a real but
modest tradeoff, consistent with this hazard shape being relatively
rare in real code (compilers tend to schedule independent work after a
load when they can).

Still well short of the user's 200MHz floor; continuing to iterate on
the next bottleneck (the LUI/JAL/JALR/AUIPC MEM-stage bypass cases
now dominating, a logic-depth problem rather than a memory-latency
one, so a stall won't help here -- needs a different approach).

## 2026-10-24 (cont'd) — Extra retiming passes: a second free win; fast-equality comparator tried and reverted

Two more experiments after the load-use stall, continuing toward the
user's 200MHz floor ("you are the expert... explore all possibilities,
do not give up").

**Tried and reverted**: a dedicated BEQ/BNE equality comparator
(rdata1_ex_fwd == rdata2_ex_fwd via a plain XOR+OR-reduce, bypassing
the shared ALU's own SUB result, which has a carry-chain delay a pure
equality check doesn't need). Logically sound and fully verified
(identical cycle counts on every test, identical CoreMark CRCs -- a
pure equivalence rewiring, zero behavioral change). Real, measured
FPGA result: WNS -1.909ns -> -2.153ns, a real regression, same
placement-sensitivity pattern as 2026-10-23's predict_redirect_id
experiment -- adding hardware on a path that's logically shorter can
still shift Vivado's placement decisions in ways that worsen a
different, unrelated path. Reverted (git checkout, never committed)
rather than kept on the strength of the reasoning alone, per this
session's own established rule: trust the real measurement over "this
should be faster."

**Kept**: trying additional iterations of the same already-confirmed-
valid directives (AddRetime/Explore, both before AND after
route_design, not just once before it) on the load-use-stall netlith
recovered WNS -1.909ns -> -1.613ns for free -- zero RTL risk, same
reasoning as 2026-10-23's original retiming-strategy adoption (tool-
verified functionally equivalent optimizations only). Folded into
fpga/vivado_synth.tcl's fpga_top_pipelined strategy permanently,
confirmed reproducible via the real synthesis script (not just the
one-off experiment), not just the exploratory copy.

**Real, measured result**: Fmax ~84.0MHz -> ~86.1MHz (+2.5%), now
+20.4% over round 2's original 71.53MHz baseline. Current critical
path: u_core/rd_wb_reg -> u_core/mem_read_ex_reg's own reset pin --
still the same general family (a WB-stage-registered value, forwarded
through fwd_value_mem's non-load branches into the ALU, into flush,
into the ID/EX bubble's wide reset-pin fanout) that's dominated every
sweep since the load-use stall closed the load-specific case.

**A real dead end found and documented, not implemented**: considered
moving branch/JALR misprediction detection from EX to MEM (reusing the
existing EX/MEM register, so alu_result_mem -- already stable for a
full cycle -- replaces alu_result_ex as mispredict_ex's input,
instead of racing the ALU same-cycle). Traced cycle-by-cycle BEFORE
writing any code (this project's own established discipline after two
real timing bugs already found this way) and found a genuine,
fundamental flaw: the earliest wrong-path instruction (already in ID
the cycle a branch/JALR enters EX) can currently be bubbled correctly
because flush is known, conditionally, that same cycle. Delaying
flush's own computation to MEM means that earliest slot can NO LONGER
be conditionally bubbled -- by the time EX knows "is this actually a
misprediction," the instruction behind it has already moved on. The
only fix would be an UNCONDITIONAL bubble on every branch/JALR
regardless of prediction correctness -- reintroducing the exact
"every branch pays a stall" cost structure this whole session's
branch-prediction work was built to eliminate (26.6% of CoreMark's
cycles were pure overhead before prediction existed). Not pursued:
the IPC cost would likely exceed the Fmax gain, and this needs a
properly-designed alternative (not a quick fix) if revisited.

## 2026-10-24 (cont'd) — synth_design -retiming: third free win; ASIC re-measured, timing still clean

**synth_design -retiming** (its own flag, separate from phys_opt_design's
post-placement retiming): Vivado's own help text documents it as
"maintains the original behavior and latency of the circuit and does
not require changes to the RTL sources" -- same zero-RTL-risk category
as the other two retiming wins this round. WNS -1.613ns -> -1.504ns,
Fmax ~86.1MHz -> ~86.9MHz. Confirmed reproducible via the real
fpga/vivado_synth.tcl script, not just the one-off experiment.
Combined effect of all three free synthesis-strategy wins plus the
load-use stall this session: Fmax 71.53MHz -> 86.93MHz, +21.5% over
round 2's original baseline.

**ASIC re-measurement** (closing a gap explicitly flagged open since
2026-10-23: "ASIC numbers were NOT re-measured against either fix this
round"): re-ran the OpenLane/sky130 flow for core_pipelined against the
load-use-stall RTL at the same CLOCK_PERIOD=29 (~34.5MHz) that closed
cleanly before. Result: timing still closes cleanly (Checker.SetupViolations
and Checker.HoldViolations both report none found; post-PNR STA shows
positive slack on every reported path; LVS passes) -- confirming the
load-use stall doesn't regress ASIC timing closure at this target.

One real, unexplained anomaly found, flagged honestly rather than
silently accepted: this run reported 53 antenna violations (27 pin +
26 net) versus the previously-documented "2 antenna violations,"
and 2,832,096 Magic DRC errors versus KLayout DRC's 0 errors on the
exact same GDS -- a stark disagreement between two independent DRC
checkers on identical geometry strongly suggests a Magic rule-deck or
tool-configuration issue in this specific run, not 2.8 million genuine
new design violations appearing from an RTL change that only touched
timing/control logic, not geometry-relevant structure. Not
investigated further this round (lower priority than the user's
stated FPGA Fmax target) -- flagged as a real, open discrepancy to
resolve before trusting this run's DRC/antenna numbers for any
ASIC-track decision.

## 2026-10-24 (cont'd) — A real, viable path past the current ceiling: moving branch/JALR resolution to MEM (analyzed, NOT implemented this round)

The current dominant critical path (u_core/rd_wb_reg -> u_core/ras_predict_ex_reg's
reset pin, ~86.9MHz) is structurally the same "ALU result -> flush ->
wide reset-pin fanout" family that's dominated every sweep since the
load-use stall closed the load-specific case. Unlike the load case,
there's no memory latency to hide behind a stall here -- mispredict_ex/
ras_target_mismatch_ex genuinely need alu_result_ex, computed THIS
cycle, racing the shared ALU's own mux-select+carry-chain delay before
fanning out to the PC register, dmem's write-enable decode, and
multiple ID/EX control registers' reset term, all in one cycle.

First idea considered and REJECTED outright (no code written): move
misprediction detection from EX to MEM, reusing alu_result_mem (already
stable a full cycle, no racing-the-ALU problem) instead of alu_result_ex.
Naive version requires bubbling EVERY branch/JALR unconditionally
(since the earliest wrong-path slot can no longer be conditionally
caught -- by the time EX knows "is this actually a misprediction," the
next instruction has already moved on) -- this would reintroduce
the exact "every branch pays a stall regardless of prediction
correctness" cost this whole session's branch-prediction work was
built to eliminate (26.6% pure overhead, pre-prediction). Correctly
rejected without needing to write or test anything.

**Revised idea, found viable on a second, more careful pass**: add a
bubble to the EX/MEM register itself (currently ungated, reset-only),
gated by the NEW MEM-stage flush -- timed to land exactly when the
earliest wrong-path instruction ("P" in the cycle-by-cycle trace below)
is sitting in EX, the same cycle flush becomes known. This avoids the
unconditional-stall problem entirely: P is caught conditionally, same
as today, just by a different register.

**A real bug found on this second pass, before writing any code** (same
discipline that's caught two real bugs already this session): tracing
cycle-by-cycle with explicit labels (branch in EX at cycle E; P =
whatever's in ID during E, the first wrong-path instruction; Q =
fetched during E+1, decoded E+2; R = fetched E+2, decoded E+3) shows P
is correctly caught by the new EX/MEM bubble (checking flush during
E+1, when P is in EX) -- but Q, which enters EX unconditionally at the
E+1->E+2 edge (checked using E+1's signals, where flush_d is still 0 --
it lags flush by one register, only catching up during E+2), then
tries to enter MEM at the E+2->E+3 edge using E+2's signals, where
flush itself has ALREADY reset to 0 (the original branch has moved
past MEM into WB by then). Q falls through a genuine gap between the
EX/MEM bubble's one-cycle window and the ID/EX bubble's own window
starting one cycle too late to cover it.

**The fix**: the EX/MEM bubble needs TWO terms, not one -- `flush ||
flush_d` (reusing flush_d, which already exists for pc_next's own
redirect). Re-tracing with this fix confirms Q is now caught (via
flush_d during E+2, when Q is in EX trying to enter MEM) and the full
sequence (P, Q, R, and one more, S, entering EX at E+3->E+4, caught by
flush_d2) resolves correctly with no further gaps found three passes
in -- four wrong-path instructions total, not three, meaning the
misprediction penalty grows from 3 to 4 cycles under this scheme, a
real but bounded cost (unlike the first idea's unconditional one).
Estimated real cost from CoreMark's own instrumentation: ~52,110
events (mispredict_events + unpredicted/mispredicted JALRs) each
costing one more cycle -- roughly +4.9% total cycles, i.e., a
CoreMark/MHz hit in that neighborhood, not the >10% an unconditional
stall would cost.

**Why this isn't implemented this round**: this is the single biggest,
riskiest change considered this session -- bigger in scope than the
load-use stall, which itself needed three subtle interactions found
and fixed before trusting it. Already found and fixed one real bug
on a second pass; have NOT yet traced the full interaction with RAS
push/pop (which also bypasses the EX/MEM register directly, same as
dmem's we_i -- both would need an explicit `&& !flush` gate using the
new MEM-stage flush, on top of the EX/MEM register's own new bubble),
nor with load_use_stall, nor built the dedicated test this would need
(a mispredicted branch immediately followed by a store and by a
call/return, specifically targeting the exact gap this analysis found
and fixed analytically but hasn't yet been exercised against real
simulation). Rather than rush a correctness-sensitive redesign of this
scope into the stable, fully-verified +21.5% gain already achieved and
committed this round, documenting the complete plan here -- including
the one bug already found and fixed on paper -- so it's a concrete,
de-risked starting point for whoever picks this up next, rather than
something attempted under time pressure.

## 2026-10-24 (cont'd) — route_design's own AggressiveExplore; critical path is now route-dominated, not logic-dominated

**A key diagnostic finding before any more RTL work was considered**:
checked the current critical path's own delay breakdown (WNS -1.504ns,
u_core/rd_wb_reg -> u_core/ras_predict_ex_reg's reset pin) and found
it's 83.4% route delay, only 16.6% logic (11 logic levels, no carry
chain at all -- the ALU/comparison-depth problem that dominated every
earlier sweep is genuinely gone). This matters because it directly
invalidated a much bigger change that was being seriously considered
(see below) before any code was written for it.

**A substantial architectural change analyzed and correctly abandoned
without implementation**: moving branch/JALR misprediction detection
from EX to MEM (reusing the already-stable alu_result_mem instead of
racing the ALU same-cycle), to address the "ALU depth + wide fanout"
problem the way the load-use stall addressed the load-specific case.
Worked through this in real depth: a naive version needs an
unconditional bubble on every branch/JALR (correctly rejected without
writing code -- would reintroduce the exact cost this session's
branch-prediction work eliminated). A revised version (bubble the
EX/MEM register itself, timed to catch the earliest wrong-path
instruction) was found viable on a second pass, including finding and
fixing a real, subtle gap in that second pass itself (one wrong-path
instruction falls through both bubbles unless the EX/MEM bubble uses
two terms, flush||flush_d, not one) -- cross-checked via two
independent methods (direct cycle-by-cycle trace and instruction-count
accounting) until they agreed: 4 wrong-path instructions, not 3,
costing roughly +4.9% cycles, a real but bounded cost, confirmed NOT
the unconditional-stall problem initially feared.

Despite all that work checking out, it was abandoned once the delay
breakdown above showed the CURRENT bottleneck is no longer an ALU-
depth problem at all -- it's routing. This change targets logic
depth; it would do little to nothing for a path that's 83% route
delay already. Correctly not implemented, given it would have been
this session's biggest, riskiest RTL change for a bottleneck it
doesn't actually address. Kept as a fully-documented, de-risked plan
(including the bug found and fixed on paper) for whenever the
critical path becomes logic-dominated again.

**What was tried instead, given the route-dominated finding**:
place_design's own -directive AggressiveExplore, confirmed STILL
rejected at runtime on this netlist (same inconsistency found earlier
this session: listed in place_design's own help text, rejected by the
tool itself -- "not a recognized directive"). But route_design has its
OWN, separate AggressiveExplore directive, in a different namespace,
which DOES work: WNS -1.504ns -> -1.446ns (~86.9MHz -> ~87.4MHz).
Folded into fpga/vivado_synth.tcl with a catch/fallback to
HigherDelayCost, confirmed reproducible via the real build script.

**Running total of this round's synthesis-strategy wins** (all zero
RTL risk, all confirmed via the real build script, not just one-off
experiments): extra phys_opt_design iterations, synth_design
-retiming, route_design AggressiveExplore. Combined with the load-use
stall: Fmax 71.53MHz -> 87.37MHz, **+22.1%** over round 2's original
baseline. Diminishing returns are now clearly visible in the
synthesis-strategy wins themselves (+14.7%, then +2.5%, then +0.95%,
then +0.5%) -- this lever is close to exhausted at this density.

Given the critical path is now routing-dominated with only moderate
(11-level) logic depth and low utilization (9% LUT, 4% FF -- not
congestion-limited), the remaining lever to meaningfully move Fmax
further would be manual floorplanning (pblocks, physical placement
constraints) -- a genuinely different discipline from the RTL/
synthesis-strategy work this session has been doing, not attempted
this round.

## 2026-10-24 (cont'd) — ASIC Fmax more than doubles: 29ns -> 13ns, same load-use-stall RTL

Direct follow-up to checking the ASIC-vs-FPGA delay composition (user
asked "does that look different on ASIC vs FPGA?"): pulled the ASIC
flow's actual detailed timing report (report_checks, not just the
summary) and found the opposite split from FPGA -- ~2.50ns cell
(logic gate) delay vs ~0.011ns net (wire) delay on the worst path,
i.e. essentially ALL logic depth, almost no wire delay. This is the
inverse of the FPGA finding (83% route / 17% logic) and makes sense
architecturally: sky130 standard-cell wires are short and low-
resistance for a design this small, while a long chain of small,
discrete gates (mux2/nand2b/and3/a21o/a31o/o22a were in the actual
path pulled) each contributes real, stacking intrinsic delay. The
worst path's source was u_dmem_macro's own output register -- the
same general "memory-read value feeding downstream logic" family as
the FPGA bottleneck, though the exact anonymized gate chain wasn't
traced back to a specific RTL signal.

That logic-depth-dominated finding meant the "move misprediction
detection to MEM" idea shelved for FPGA (because FPGA's bottleneck had
become route-dominated) could be the right fit for ASIC specifically.
Before pursuing that, re-checked the ASIC flow's own real margin:
the previously-documented 29ns (~34.5MHz) clean-closure point was
established by a sweep (25ns fail -> 28ns barely fail -> 29ns clean)
that stopped at the first clean result, same methodology this
session's own re-check used -- it never verified how much slack 29ns
itself had to spare, or what the FPGA-side lesson (pre-route STA can
be meaningfully pessimistic; post-route/post-PNR optimization often
recovers a lot) would imply for ASIC too.

Swept CLOCK_PERIOD directly instead (same load-use-stall RTL this
whole session has been verifying, no code change for this part):
18ns clean (WNS=0, source shifted away from the SRAM macro to a
different register-pair), 13ns clean (WNS=0, WHS=0, LVS passes),
12ns barely fails (WNS=-0.35ns), 10ns clearly fails (WNS=-1.19ns,
OpenROAD's own repair step explicitly reports "unable to repair all
setup violations"). **13ns (~76.9MHz) is the real, confirmed clean-
closure point** -- CLOCK_PERIOD updated in config.json accordingly.
Antenna (27 pin/26 net violations) and the Magic-vs-KLayout DRC
discrepancy (2,832,096 vs 0) are IDENTICAL across every period tested
(29/18/13/12/10ns) -- further confirming, not just asserting, that
this is a persistent tool/rule-deck issue independent of timing
closure, not a new design regression.

Honest attribution: this is NOT purely the load-use stall's own
effect in isolation -- it's that fix PLUS, genuinely, actually
sweeping for the tightest achievable period this time, which the
original 29ns measurement never did. Without re-running the OLD
(pre-load-use-stall) RTL through the same tight sweep, the exact
split between "the RTL fix helped" and "the old number was just
measured less thoroughly" isn't fully separable from today's data
alone. What's confirmed: the current, real-RTL ASIC Fmax is ~76.9MHz,
more than double the previously-documented 34.5MHz, with a core
clock period more than 2x tighter -- a substantial, real finding
either way, not an artifact of a different flow or floorplan (DIE_AREA,
macro_placement.cfg, and every other config field besides
CLOCK_PERIOD are unchanged from before this session).

Given this, revisit the "move misprediction detection to MEM" idea
for the ASIC track specifically only after confirming (via the same
report_checks-level detail used here) that logic depth, not something
else entirely, is still the dominant cost at 13ns -- not yet done.

## 2026-10-25 — Root-causing the "2.8M Magic DRC errors": a production-quality investigation

User reframed priorities: "aiming for quality class A production ASIC quality,
efficient and clean chip" -- which makes signoff cleanliness (DRC/LVS/antenna),
not additional Fmax, the actual gating factor for calling this ASIC-ready.
Decided to root-cause the Magic-vs-KLayout DRC discrepancy properly rather
than continue flagging it without investigating.

**The 2,832,096 number is not what it appears to be, and is now fully
understood, not just suspected:**

1. Parsed the raw DRC report directly (sum of per-rule-category violation
   counts, cross-checked against the report's own total: exact match,
   2,832,096). 31 distinct rule categories are involved, including several
   that are explicitly SRAM-internal transistor-level rules ("poly overhang
   of SRAM core transistor", "P-Transistor in SRAM core width", "Diffusion
   contact to SRAM gate").
2. Computed the centroid of every single violation's bounding box (all
   2,832,096 of them) against the SRAM macro's own known placement
   (50,50 to 529.78,447.5, per macro_placement.cfg): **99.98% (2,831,608 of
   2,832,096) fall inside the macro's own footprint.** This is not a
   sample or an estimate -- every single reported coordinate was checked.
3. Root cause, confirmed by tracing the actual OpenLane/Magic mechanism
   (read openlane/steps/magic.py and scripts/magic/*.tcl directly, not
   guessed): this project registers the SRAM macro via the older
   EXTRA_LEFS/EXTRA_LIBS/EXTRA_GDS_FILES/MACRO_PLACEMENT_CFG variables
   (which OpenLane's own flow.py describes as loading files
   "indiscriminately" and which it explicitly warns are deprecated:
   "[Odb.ManualMacroPlacement] Using 'MACRO_PLACEMENT_CFG' is deprecated").
   The proper, modern MACROS variable is what carries the "treat as a
   pre-verified black box, don't re-expand or re-check its internals"
   metadata through the flow (confirmed via MAGIC_MACRO_STD_CELL_SOURCE's
   own docstring and the read_macro_gds_blackbox mechanism in
   scripts/magic/common/read.tcl, both gated specifically on the MACROS
   variable). Without it, the macro's full internal GDS geometry gets
   merged as flat, undifferentiated layout and Magic's generic foundry
   rule deck gets run against it -- rules meant for general standard-cell
   layout, not a memory compiler's dense, specially-characterized bitcell
   array, which routinely uses minimum-spacing tricks that are
   legitimately exempted for a pre-qualified SRAM generator (OpenRAM, in
   this case) but look like violations to a generic checker. This is a
   real, well-understood methodological gap, not a design defect -- a
   production tapeout would waive or black-box a vendor/compiler-qualified
   hard macro's internals from its own DRC run as standard practice, not
   re-verify geometry the macro generator's own qualification flow
   already covers.

**Attempted the proper fix (migrate to MACROS), found a real, separate
blocker, did not force it through:** migrated config.json to the modern
MACROS variable (full per-instance location/orientation, gds/lef/lib
paths). This is the methodologically correct fix. It hit a new, different
error during Magic.StreamOut: "Unknown layer/datatype in boundary,
layer=33 type=42" while reading the macro's own GDS cell
"sky130_fd_bd_sram__openram_dp_cell_cap_row". Traced this with a
dependency-free raw GDS binary parser (no gdstk/klayout bindings
available in this environment): layer 33 is sky130's CP1MADD
("mask-add") layer; datatype 43 on that layer is a defined LABEL
purpose in Magic's own sky130A-GDS.tech file, but datatype 42 (a drawn
BOUNDARY, not a label) on the same layer is NOT defined there --
confirmed by direct inspection of the installed tech file, not
assumed. Websearched for this exact combination (OpenRAM sky130
cap_row + Magic + this layer) and found no documented fix -- this
looks like a genuinely obscure gap in Magic's stock sky130 tech file
against this specific macro's GDS, most likely never hit by projects
that black-box the macro from the start (which is exactly why they
don't hit it) rather than something with a known one-line resolution.
Did not patch Magic's shared, foundational PDK tech file to work
around an unconfirmed single-macro quirk -- that risks the PDK
installation for every other flow using it, for a fix that's not yet
understood well enough to apply safely. Reverted the MACROS migration
(git checkout, never committed) back to the confirmed-working
EXTRA_LEFS-based config.

**The remaining 0.02% (488 violations, all one rule) is real, localized,
and a known class of floorplan issue -- not a mystery:** all 488 are
"All nwells must contain metal-connected N+ taps (nwell.4)", in a
perfectly regular grid (identical 34.42um x 2.83um boxes, spaced exactly
5.44um apart) at exactly four X-positions: 5.3um (the die's own left
margin) and 314.6/539.9/629.1um (all in the macro's horizontal halo --
539.9 is ~10um past the macro's own right edge at 529.78). This is the
standard "no standard-cell rows near a macro's halo or the die boundary
means no tap cells there either, but a PDN ring/strap's N-well still
crosses that margin" pattern -- OpenLane's own FP_MACRO_HORIZONTAL_HALO
variable (controls how much row-cutting happens around a macro) is the
relevant lever, confirmed to exist in openroad.py, but tuning it safely
(narrow it too far and it risks a different macro-spacing violation
instead) needs iterative floorplan work this session didn't attempt --
flagged as the single remaining, genuinely open, real DRC item, not
glossed over.

**Honest "production quality" status, stated directly**: timing closes
cleanly at 13ns (~76.9MHz, WNS=0/WHS=0) and LVS passes -- both genuinely
clean. DRC is NOW UNDERSTOOD rather than a 2.8-million-line mystery:
99.98% is a standard, justifiable macro-exclusion case (not a defect),
and the real, open remainder is one well-characterized, localized,
488-instance floorplan issue with a known class of fix not yet applied.
Antenna (27 pin / 26 net violations) has not been root-caused with the
same rigor this round and remains an open item for the same "production
quality" bar.

## 2026-10-25 (cont'd) — Antenna violations: real reduction via repair-pass tuning, non-monotonic

Continuing the production-quality push to the other flagged-but-
unexamined item: antenna violations (27 pin / 26 net at the confirmed-
working 13ns config). Checked the actual antenna report in detail first
rather than assuming: these are genuine, physical antenna-ratio
violations (plasma-etch gate-damage risk during fabrication, not a
tool artifact like the DRC count) -- OpenROAD's own repair_antennas
step already inserts diodes (305 antenna cells in this design) and
fixes most violations automatically; the ones that remain are all
"barely over" (ratio 1.00x-1.58x of the 400% threshold, confirmed by
reading antenna_summary.rpt directly), and several trace to real,
identifiable RTL signals (u_core.gen_dmem_sram.u_dmem.dout0[8],
u_core.instr_id[15]) with long, high-fanout routes -- consistent with
this session's whole Fmax investigation's own findings about which
signals end up with long routes.

GRT_ANTENNA_ITERS/GRT_ANTENNA_MARGIN (repair_antennas' own iteration
count and over-fix margin) were already above OpenLane's defaults (10
vs default 3, 25% vs default 10%) from an earlier session, so this
wasn't virgin territory. Swept further: 25 iters / 50% margin -> 13/13
(real, confirmed-reproducible improvement, ~52% reduction, timing
still clean WNS=0/WHS=0, LVS still passes). Pushing further was NOT
monotonically better -- 50 iters / 100% margin made it WORSE (98 pin /
94 net, a real regression: more aggressive diode/jumper insertion
changes routing, which can create new antenna violations elsewhere),
and 20/40 (between the two) gave 18/16, also worse than 25/50. This is
a genuine, confirmed non-monotonic optimization landscape, not noise --
each setting was run and measured, not assumed. Settled on 25/50 as
the best point found; a finer sweep around it might find marginal
further improvement but wasn't pursued given the non-monotonic
behavior makes each additional data point costly (one full OpenLane
run, ~8 minutes) for uncertain return.

Config.json updated: GRT_ANTENNA_ITERS 10->25, GRT_ANTENNA_MARGIN
25->50.

**Updated production-quality status**: timing clean (13ns, WNS=0/
WHS=0), LVS clean, DRC understood (99.98% is a standard macro-
exclusion case, not a defect; the real 0.02% remainder is one
characterized, localized floorplan-halo issue). Antenna improved from
27/26 to 13/13 via a confirmed, reproducible, zero-RTL-risk config
tune -- real violations remain (not zero), but meaningfully reduced
and no longer an un-investigated anomaly. The combination of a
localized nwell.4 floorplan fix (FP_MACRO_HORIZONTAL_HALO tuning, not
yet attempted) and further, more careful antenna-margin search around
25/50 are the two concrete remaining levers for a fully clean DRC/
antenna signoff.

## 2026-10-25 — Real data-corruption bug in the ASIC memory wrapper (dmem_sram.sv), found and fixed

Found while reading dmem.sv and dmem_sram.sv side by side during the
200MHz timing work (planning a load-formatting change). The two data
memories were assumed to share semantics, and only dmem.sv (the
flip-flop model) is ever verified by riscv-arch-test -- the suite's
memory layout needs far more than the SRAM macro's 1KB, so the ASIC's
real memory had never been checked against the within-word-misaligned
behavior CLAUDE.md says is supported.

dmem_sram.sv steered a halfword by byte_sel[1] alone and wrote all
four bytes for any word access regardless of offset. Its own header
justified this with "nothing in decoder.sv/core.sv generates a
misaligned access anyway" -- false: any load/store with a computed
address can, and arch-test's Misalign suite exists to generate them.

New directed test, tb_core_pipelined_misalign.sv, runs one program
against either memory (parameter USE_SRAM). Before the fix:
dmem.sv 11/11 PASS (confirming the expected values), dmem_sram.sv
**8/11 FAIL** -- a halfword store at offset 1 wrote bytes 0-1
instead of 1-2, clobbering a neighbouring byte (0x11223344 ->
0x1122AABB, expected 0x11AABB44); a word store at offset 2 overwrote
the entire aligned word instead of being suppressed; loads returned
the wrong bytes for the same cases. Real silicon data corruption,
not a cosmetic difference.

Fix: dmem_sram.sv's wmask0/din0/rdata_o tables now mirror dmem.sv's
exactly -- halfword at offsets 0/1/2 writes lanes 0-1/1-2/2-3,
offset 3 and any non-zero word offset produce wmask0=0 (the macro
writes only masked bytes, confirmed in its behavioral model, so a
zero mask is a true no-op) and read back as 0. After: both memories
11/11 PASS; tb_core_pipelined_loadstore_sram and the single-cycle
core's tb_core_loadstore_sram still pass (core.sv's ASIC build shares
dmem_sram.sv and gets the same fix with no change to core.sv itself).

Test program (sim/progs/misalign_within_word_test.hex):

```
    li   x1, 0x100;  sw x0, 4(x1)
    li   x2, 0x11223344;  sw x2, 0(x1)
    lhu  x3, 1(x1)    # 0x2233          lh  x4, 1(x1)    # 0x2233
    lbu  x5, 3(x1)    # 0x11
    li   x6, 0xAABB;  sh x6, 1(x1);  lw x7, 0(x1)        # 0x11AABB44
    li   x8, 0xCCDD;  sh x8, 3(x1)  # crossing: not performed
    lw   x9, 0(x1)    # 0x11AABB44      lw  x10, 4(x1)   # 0
    lhu  x11, 3(x1)   # crossing: 0
    li   x12, 0x55667788;  sw x12, 2(x1)  # crossing: not performed
    lw   x13, 0(x1)   # 0x11AABB44      lw  x14, 2(x1)   # crossing: 0
    li   x15, 0x8001;  sh x15, 1(x1)
    lh   x16, 1(x1)   # 0xFFFF8001      lw  x17, 0(x1)   # 0x11800144
```

## 2026-10-25 (cont'd) — 200MHz ASIC campaign, round 1: flow settings + forwarding restructure

User: "We need a minimum 200 MHz to be useful." Target sky130 at
CLOCK_PERIOD=5ns. All ASIC numbers below are post-route OpenROAD STA
at nom_tt_025C_1v80 (the only corner the SRAM macro has a liberty
for -- see the "corners" caveat below), 5ns target, unless noted.

**Ceilings established first** (before changing anything):
- SRAM macro liberty: minimum_period 1.791ns, dout clock-to-out
  0.34-0.48ns -- but launched from the FALLING clock edge
  (timing_type falling_edge). At 200MHz that leaves ~2.0ns for
  anything consuming dout in the same cycle. Fine as long as only a
  register follows it (stage 3e already removed the MEM-stage load
  bypass). Caveat: OpenRAM's sky130 libs are model-derived, not
  silicon-characterized.
- Only sky130_fd_sc_hd (high density, slowest family) is installed;
  hs is available via volare if needed.
- The flow had every timing optimization off: SYNTH_STRATEGY "AREA 0"
  (default), PL_TIME_DRIVEN and PL_ROUTABILITY_DRIVEN explicitly false
  (disabled during an old memory blowup later traced to an oversized
  die and an inherited slew constraint, both since fixed), and only
  ever run against loose clock targets.

**Flow (zero RTL risk):** OpenLane's SynthesisExploration flow ran all
9 ABC strategies at 5ns (pre-placement): AREA 0 -9.74ns WNS vs DELAY 4
-4.18ns (8098 vs 6234 gates). DELAY 4 + timing-driven and
routability-driven placement re-enabled (peak RAM 3.4GB -- the old
memory problem is gone): **old RTL, post-route WNS -4.22ns -> ~9.2ns,
~108MHz** (vs ~81MHz with the old AREA 0 flow).

That critical path was: mem_read_wb (WB control) -> the 5-way WB
result mux (~2.3ns) -> forwarding mux -> ALU (~1.9ns) -> 32-bit
zero-detect on the ALU result (~2.6ns) -> flush -> pc_next -> pc.

**Stage 3f -- forwarding restructure (exact retiming, bit-identical
simulation):** every forwarding-mux input and select is now a flop.
result_mem (instruction's final non-load value, selected in EX) and
wdata_wb (final writeback value, selected in MEM) are single
registers; forwarding selects are compared in ID one cycle early and
registered (rd_mem(t+1)==rd_ex(t) etc. -- EX->MEM->WB always advance
unconditionally, so this is an identity, not an approximation).
Dedicated branch comparator (eq/lt/ltu from the forwarded operands,
type pre-decoded in ID) instead of reusing the ALU; mispredict =
cmp_nz ^ br_invert with br_invert = taken_on_zero ^ predict_taken
folded in ID; redirect target picks pc+4/pc+imm from predict_taken
alone (the comparator is out of the target mux). RAS predict now
also requires imm==0 (the `ret` idiom) so verification is an
equality compare on rs1, no adder. **-> WNS -1.30ns, ~159MHz.**

**Stage 3g:** predict_redirect_id no longer gated by the raw flush
(only its registered copies) -- the change verified bit-identical and
reverted on 2026-10-23 for FPGA placement noise; on ASIC the 3f
critical path ended exactly there (comparator -> flush ->
predict_redirect_id -> pc_next -> pc). Re-traced against the current
code including load_use_stall (mutually exclusive with flush).
**Stage 3h:** flush no longer drives the nine ID/EX control flops'
synchronous clear; it feeds one ex_killed flop, and the *_ex names
are now the gated (*_q && !ex_killed) signals every consumer already
used -- exact equivalence, flush fanout 10+ -> 2. **3f+3g+3h -> WNS
-0.81ns, ~172MHz.** FPGA (Vivado, same RTL): **now meets the board's
100MHz constraint with +0.283ns slack (>= ~103MHz, was 87.4MHz)**,
and LUTs 1930 -> 1639 (-15%), FFs 1730 -> 1461 (-16%) since the
MEM/WB stages lost five redundant fields each.

**Stage 3i -- dedicated AGU adder (rs1 + imm):** loads, stores and
JALR only ever ask the ALU for rs1+imm (decoder.sv: alu_src_b=1,
ALU_ADD for exactly those three). Taking the dmem address from
alu_result made the SRAM pins and byte-select inherit the ALU's
worst path, because its 10-way op mux also carries SLT and the shifts.
Result: SRAM-pin and byte_sel violators gone -- but overall WNS went
-0.81 -> **-1.31ns**: the ALU adder itself mapped worse this run
(carry chain ~2.4 -> ~2.8ns). Yosys's only $lcu implementation is
Brent-Kung (9 serial prefix levels at 32 bits), so adder speed is at
the mercy of ABC's restructuring and shifts run to run. Kept (it
removes a real logical dependency); next step is an explicit
Kogge-Stone adder so the structure is deterministic.

**Reset synchronizer (production correctness):** both top levels
passed the raw, asynchronous reset pin straight into the core's
synchronous resets (~1,700 flops) -- release could land metastable,
and the pin's input delay sat in series with the reset fanout. New
rtl/rst_sync.sv (async assert, sync deassert, 2 flops) in
asic_core_pipelined_top.sv and fpga_top_pipelined.sv; the core keeps
its "rst_ni is synchronous" contract, so testbenches are unaffected.

Every RTL step above: full 17-testbench regression, CoreMark
(1,059,945 cycles, CRCs match, every instrumentation counter
identical), riscv-arch-test 39/44 with every per-test cycle count
identical, both SRAM load/store tests -- bit-identical throughout.

**Corners caveat (production quality):** all ASIC numbers are TT
25C 1.8V only, because the SRAM macro ships only that liberty. Real
signoff needs SS/FF corners; a slow corner would be meaningfully
slower. Flagged, not solved.

## 2026-10-25 — 200MHz campaign, stages 3j–3n (sky130 post-route, TT, 5ns target)

| Stage | Change | WNS @5ns |
|---|---|---|
| 3j | Kogge-Stone adder, one-hot ex_alu, pre-muxed operand B, KS AGU | −0.658 |
| 3k | `(* keep *)` on every prefix level (isolated bench: `+` 2.46ns, unprotected KS 2.89ns, kept KS 1.78ns); branch compare back to plain `<` (ABC's own 1.39ns beat both KS carry-out 1.56 and a dedicated carry tree 1.47); `FAST_ADDERS` param, FPGA uses `+`/CARRY4 | −0.437 |
| 3l | load_fmt: load decode moved to EX, MEM side is one AND-OR on the raw SRAM word | −0.636 (SRAM path wire-dominated; see floorplan) |
| 3m | one-hot forwarding: priority + register-operand zeroing done in ID, EX forward is one AND-OR | −0.600 (EX paths −0.07; SRAM path −0.60) |
| 3m + compact floorplan | die 900²→680² µm (0.81→0.46mm²), density 0.3→0.5, macro top-left FN so all port-0 pins face the logic | **−0.498 (~182MHz)**, SRAM path now meets |
| 3n | load_use_stall becomes the PC write enable instead of a pc_next mux level | −0.380 (~186MHz), TNS −1.22 |

Every stage is bit-identical in simulation: CoreMark 1,059,945 cycles, arch-test 39/44 with identical per-test cycle counts, all unit/core testbenches, misalign on both memories.
FPGA (Arty A7, 100MHz): 3k +1.148ns, 3m +0.851ns slack, ~1580 LUTs.
Findings: macro orientation S was worse than N on the old floorplan. Run-to-run placement noise is about ±0.2ns, so single-run A/B results are indicative only. Yosys merges duplicate flops even with `keep` on the wire; a `keep_hierarchy` wrapper module prevents it, which matters for the next fix, fanout-isolating the rs1/rs2 copy used by the load-use compare.

## 2026-10-27 — 200MHz reached (sky130 hd, post-route, TT, 5ns)

| Stage | Change | WNS @5ns |
|---|---|---|
| 3o | Fanout isolation via `keep_dup.sv` (`keep_hierarchy` modules, which Yosys cannot merge): a dedicated register copy of rs1/rs2 for the load-use compare, and dedicated forwarded-operand copies with their own select flops for the ALU adder and the AGU. `DUP_CRITICAL` parameter, 0 on FPGA | −0.628 (fetch-redirect adder now worst) |
| 3p | Dedicated ID-stage JAL and branch target adders from raw instruction bits, selected after the add (no immediate-format mux in front) | **density 0.55: +0.005 setup / +0.127 hold, 0 violations = 200MHz met**; density 0.50: −0.088 (SRAM read path) |

The resizer flags `RUN_POST_GRT_RESIZER_TIMING` / `DESIGN_REPAIR_REMOVE_BUFFERS` made results worse in both A/B pairs (3l, 3n), so they are not used.
FPGA (Arty A7, 100MHz, `FAST_ADDERS=0`, `DUP_CRITICAL=0`): 3o +1.371ns slack (~116MHz), 1588 LUTs.
All stages are bit-identical in simulation (CoreMark 1,059,945 cycles, arch-test 39/44 with identical cycle counts).
Caveats: the closing margin is 5ps on top of 0.25ns clock uncertainty and 5% derating; the SRAM macro only has a TT liberty, so this is a TT-corner result; the 0.50 sample's −0.088 shows the SRAM read (falling-edge launch, half-cycle budget) is the next limiter.

## 2026-10-28 — Correction: the 200MHz closure was on a partly pruned core

The ASIC build's instruction memory is a ROM holding one fixed test program (`diverse_opcodes.hex`). Through a plain instruction register, synthesis propagated that program's constants into the core and deleted everything it never uses. The 3p netlist (`b4e1de4`) kept only **16 of the 31 registers** (480+32 regfile flops), plus less decode logic. Its "200MHz met" (+0.005ns, 98.1k µm² cells, 0.46mm² die) therefore describes a core with about half its register file missing. It is not a valid result for the real design and is superseded below.

Found while testing a one-hot pre-decoded regfile read (`regfile_oh.sv`, stage 3q): its address flops sit behind a `keep_hierarchy` boundary, so the pruning stopped and the area jumped to 128k µm².

**Fix (measurement contract):** with `DUP_CRITICAL` (the ASIC build), the instruction register itself is a `keep_reg`, a `keep_hierarchy` boundary. Synthesis can no longer see the program, so it synthesizes the complete core, as a chip with a writable instruction memory needs. FPGA is unaffected: Vivado never folds BRAM contents into logic, and its FF count already included all 992 regfile flops.

**Complete-core results (sky130 hd, TT, 5ns, post-route, electrical repair on):**

| Floorplan | Setup WS | Viol. | Route DRC | Cap / slew / antenna | Std-cell area | Die | Power |
|---|---|---|---|---|---|---|---|
| 680², density 0.62 | — | — | GRT congestion failure | — | — | 0.46mm² | — |
| 720², density 0.55 | — | — | GRT congestion failure | — | — | 0.52mm² | — |
| 720², density 0.55, GRT_ADJUSTMENT 0.15 | −0.031 (~199MHz) | 4 | 0 | 61 / 29 / 48 | 138.8k µm² | 0.52mm² | 35.3mW |
| 780², density 0.50 | −0.128 (~195MHz) | 2 | 0 | 69 / 74 / 43 | 141.7k µm² | 0.61mm² | 35.9mW |

The one-hot regfile read (`ONEHOT_RF=1`) also failed global routing at 680/720 and is now off by default (kept for evaluation).
The dout0 buffer experiment (hard-instantiated `buf_4` per SRAM output) was reverted. About 11fF of each pin's 27.6fF max_capacitance is inside the macro's own pin shape, and the escape route couples to the adjacent din0 pins, so a buffer cannot fix the overshoot. It is an OpenRAM characterization limit, like the 40ps input-slew limit on addr0/wmask0.
Post-route electrical repair (`RUN_POST_GRT_DESIGN_REPAIR`) is deterministic and timing-neutral. A max wire length of 450µm fixes the long AGU→SRAM address nets but costs about 50ps.

Open: the flop-based register file dominates both area and routing congestion. The ROM instruction memory is also not what a chip would ship. Both point at the memory-architecture item: a real instruction memory, and possibly a latch- or macro-based register file.

## 2026-10-29 — Latch-based register file (stage 3r): smaller, but CTS-limited

`regfile_oh.sv` now has `LATCH=1`: one `dlxtp` latch per bit, and one `dlclkp` clock gate per register enabled from the MEM-stage write (`reg_we_mem`/`rd_mem`), so each latch is transparent during the WB cycle's high phase with D = `wdata_wb`. A read in the WB cycle sees the new value through the open latch, replacing the bypass. Reset enables every gate with D forced to 0, aligned through a registered reset. Precondition: no write in the first cycle out of reset, which the core meets because `reg_we_wb` is reset. `tb_regfile_oh.sv` checks all four modes (flop/latch × binary/one-hot) against `regfile.sv` in lockstep over ~200k cycles, including a mid-run reset. The core is bit-identical in simulation with it on (CoreMark 1,059,945 cycles, arch-test 39/44 with identical cycle counts).

Physical results, complete core, sky130 hd TT 5ns, post-route:

| Regfile | Floorplan | Setup WS | Viol. | Cap / slew / antenna | Std-cell area |
|---|---|---|---|---|---|
| flop | 720², GRT_ADJ 0.3 | GRT congestion failure | — | — | 138.8k |
| flop | 720², GRT_ADJ 0.15 | −0.031 | 4 | 61 / 29 / 48 | 138.8k |
| flop | 780² | −0.128 | 2 | 69 / 74 / 43 | 141.7k |
| latch | 680², density 0.55 | GRT congestion failure | — | — | 107.0k |
| latch | 720², GRT_ADJ 0.3 | −0.509 | 21 | 54 / 75 / 38 | 111.0k |
| latch | 780² | −0.340 | 10 | 44 / 76 / 20 | 113.0k |

The latch array saves 23% of cell area and routes at the default GRT derate, but timing is consistently worse. Root cause: OpenLane's CTS step does not balance the subtrees behind the 31 clock gates. Clock arrival at latch gate pins is ~2.46ns, against ~0.90ns at ordinary flops, so every register read launches ~1.5ns late. OpenROAD's `clock_tree_synthesis -balance_levels` exists for exactly this, but OpenLane does not expose it, so a custom CTS step would be needed.

The vectorless power reports are not comparable: combinational power reads ~0 and gated clocks are assumed to toggle every cycle (clock power 13.5 → 22.1mW). Real numbers need simulation activity (SAIF/VCD).

`LATCH_RF` defaults to 0 until CTS balancing is in place.

### Follow-up: level-balanced CTS does not rescue the latch regfile

`asic/flow/openlane_plugin_riscv_cpu` is a project-local OpenLane plugin, put on `PYTHONPATH`. It registers `RiscvCpu.BalancedCTS`: OpenLane's CTS step with OpenLane's own `cts.tcl` plus `clock_tree_synthesis -balance_levels`, selected per config through `meta.substituting_steps`. The OpenLane install is unchanged. `asic_core_pipelined_top` now takes `LATCH_RF` through `SYNTH_PARAMETERS`.

| Latch regfile | Clock spread (post-CTS) | Worst setup skew | Setup WS | Viol. |
|---|---|---|---|---|
| 780², unbalanced | 0.72–1.84ns | 1.34ns | −0.340 | 10 |
| 780², `-balance_levels` | 1.15–1.96ns | 1.00ns | −0.327 | 22 |
| 720² (GRT_ADJ 0.3), unbalanced | — | — | −0.509 | 21 |
| 720² (GRT_ADJ 0.3), `-balance_levels` | — | — | −0.914 | 95 |

Balancing mostly delayed the ungated tree rather than speeding up the gated branches. Each gated branch still carries the clock gate's own delay plus a 32-latch load, so roughly 0.8ns of spread remains. The flop regfile stays ahead: −0.031 at 720²/GRT_ADJ 0.15, and −0.128 at 780². **Decision: `LATCH_RF` stays 0.** The latch array would need structural changes before it can pay off: e.g. per-half-word clock gates, higher-drive gates, or useful-skew-aware CTS.

## 2026-10-30 — Fetch predecode (stage 3s); complete core meets 200MHz at TT; slow corner ~102MHz

3s: the three ID-stage redirect conditions (JAL; predicted-taken branch; RAS-predictable `ret`) are predecoded from the instruction-memory read *before* the instruction register: `imem_pipelined.sv` `predecode()`, a 3-bit `keep_reg` on ASIC, combinational from `instr_o` on FPGA. `pc_next`'s selects therefore start from flops instead of an opcode / 12-bit-zero decode tree, which was the complete core's worst path. `ras_predict_id` uses the same bit. Bit-identical in simulation: CoreMark 1,059,945 cycles; arch-test identical, cycle for cycle, to a golden regenerated from 6c087b4 (the /tmp copy was lost). Yosys needed `predecode = {...}` rather than `return {...}`.

Complete core (flop regfile), sky130 hd TT 5ns, post-route:

| Floorplan | Setup WS | Viol. | Hold WS | Route DRC | Cap / slew / antenna | Cell area |
|---|---|---|---|---|---|---|
| 780², density 0.5 | **+0.070** | 0 | +0.049 | 0 | 68 / 108 / 43 | 141.0k µm² |
| 720², GRT_ADJ 0.15 | −0.238 | 8 | +0.126 | 0 | 51 / 94 / 39 | 139.1k µm² |

The fetch path no longer appears among the violators.

**Corner caveat (production):** all flow STA is TT-only, because the SRAM macro ships only a TT liberty. A standalone OpenSTA run on the previous best layout (full_720a15) gave:

| Corner | Setup WS | Hold WS |
|---|---|---|
| TT (nom RC) | −0.031 | +0.080 |
| ss_100C_1v60 (max RC; SRAM still TT, so optimistic) | **−4.80** (≈102MHz) | **−0.140** |
| ff_n40C_1v95 (min RC) | +0.82 | **−0.042** |

The hold failures at SS and FF are the more serious production issue: hold was only ever repaired at TT. The slow-corner setup limiter is the ID-stage register-file read, which is also the FPGA's critical path.

## 2026-10-30 — Multi-corner signoff: hold clean at all corners

**Stage 3t (reverted):** I moved the regfile write-through bypass and the 3m zero-gate out of ID, forwarding instead from a new `wdata_wb2` with 4-way one-hot selects. It was functionally verified (bit-identical), but it made things worse: 780² TT −0.357 (vs 3s +0.070), SS −6.20 (vs −5.31), 270 slew violations. The premise was wrong. On the 3s layout the slow-corner limiter was already EX (`ex_killed` −5.31, `pc_redirect_target_d` −4.55, `result_mem` −4.52), not ID (`alu_b_base_ex` −4.40); the ID-limited breakdown I used came from a pre-3s layout. ID *is* the FPGA's critical path, but the FPGA can't be measured right now: the node-locked Vivado license no longer matches WSL2's network MAC after a restart (needs the user).

**SDC:** `asic/core_pipelined/core.sdc` (used as PNR_SDC_FILE and SIGNOFF_SDC_FILE) = OpenLane's base.sdc plus `set_false_path -from rst_ni`. It is an asynchronous pad feeding only `rst_sync.sv`'s two-flop synchronizer. Its removal check was the only slow-corner hold failure (−0.173), and it cannot occur functionally.

**Multi-corner flow** (`config_fp780_mc.json`):
- STA_CORNERS = TT/nom-RC, SS 100C 1.60V/max-RC, FF −40C 1.95V/min-RC;
- RSZ_CORNERS = TT + FF, so hold is repaired where it is worst and setup is optimized at TT;
- CTS at TT.

Results (3s RTL, 780², post-route):

| Corner | Setup WS | Hold WS |
|---|---|---|
| TT | +0.089 | +0.206 |
| SS (SRAM liberty TT-only) | −5.221 (≈98MHz) | +0.692 |
| FF | +0.923 | +0.035 |

**Hold is clean at every corner**, setup meets 200MHz at TT, route DRC 0. A standalone OpenSTA cross-check (`corners.sh`) reproduces every number.

Electrical, by corner:

| Corner | Slew pins (macro) | Cap pins (macro) |
|---|---|---|
| TT | 56 (12) | 60 (6) |
| SS | 713 (19) | 108 (6) |
| FF | 12 (12) | 30 (5) |

Slow-corner slew is unrepaired because design repair only sees RSZ_CORNERS.

## 2026-10-30 — FPGA: distributed-RAM register file (stage 3u)

The FPGA build was blocked: the node-locked Vivado license stopped matching after WSL2 restarted with a new virtual MAC. FlexNet ignores dummy interfaces. The working fix is the licensed MAC on the unused `eth1` (`ip link set eth1 address ...`), made persistent with a `[boot] command=` in `/etc/wsl.conf`. `lmutil` needs the system loader to run (`/lib64/ld-linux-x86-64.so.2 lmutil lmhostid`; its ELF interpreter is the absent `ld-lsb`).

3s on FPGA: +1.129ns at 100MHz (≈113MHz), 1649 LUT / 1513 FF. Critical path: instruction BRAM clock-to-out 2.45ns, then **one 264-fanout rs-field net at 4.5ns**, then the flop regfile's 32:1 LUT/MUXF7/MUXF8 tree.

3u: `regfile_oh.sv` `LUTRAM=1` (core `LUTRAM_RF`, set by `fpga_top_pipelined`) stores registers in an inferred distributed RAM (RAM32M/RAMD32, async read by address), keeping the write-through bypass. It powers up zeroed but is not re-cleared by a later reset (the ISA defines only x0). The ASIC keeps the flop array.
- Result: **+1.764ns (≈121MHz), 1117 LUT (−32%), 517 FF (−66%)**, 66 LUTs as memory.
- Next limiters tie: EX forwarding → ALU → `result_mem` (6 levels, 74% route) and BRAM → RAMD32 register read.

Verification: the core testbenches now take `-GFPGA_CFG=1` (the FPGA parameter set: `FAST_ADDERS=0`, `DUP_CRITICAL=0`, `LUTRAM_RF=1`) through `make run VFLAGS=...` and `VFLAGS=... ./run_arch_test_sweep.sh`. This is the first whole-core simulation of the FPGA configuration. CoreMark 1,059,945 cycles and arch-test are identical to the golden in both configurations, and `tb_regfile_oh` covers LUTRAM mode.

## 2026-10-30 — FPGA Fmax exploration; BRAM output register read a cycle early (stage 3v)

`fpga/vivado_synth.tcl` takes an optional period (`-tclargs fpga_top_pipelined 5`). It writes an override XDC and builds into `vivado_runs/<top>_p<period>`. Vivado stops optimizing once the 100MHz board constraint is met, so the true Fmax only shows under a tighter target. Under a 5ns target, 3u's real Fmax was **≈159MHz** (WNS −1.286), not the ≈121MHz the 10ns build implied. Running the board above 100MHz will need an MMCM in the top level.

3u at 5ns: 702 failing endpoints, nearly all starting at the instruction BRAM output, whose clock-to-out is 2.45ns without the output register.

3v: `imem_pipelined` `REG_OUT` (core `IMEM_REG_OUT`, FPGA only) reads the array from `addr_next_i` = `pc_d`, the pc register's own next state (sync reset, then write enable). The BRAM's internal latch therefore holds `mem[pc]` a cycle early, and the BRAM output register (clock-enabled by `!hold`) delivers it exactly when `instr_o` did before. The transformation is exact: lat(t) = mem[pc_d(t−1)] = mem[pc(t)]. It is not used on ASIC, where the ROM decode would land in series with next-PC.
- Result at 5ns: WNS −1.286 → **−0.562 (≈180MHz)**, 702 → 111 failing endpoints; 1281 LUT, 551 FF.
- Remaining limiters: EX forwarding → ALU → `result_mem` (13 levels, −0.56); store data → dmem BRAM DIADI (−0.49); dmem BRAM output → load_fmt → `wdata_wb` (−0.44); `pc_d` → imem address (−0.34, the expected cost).
- Bit-identical in both configs: CoreMark 1,059,945 cycles, arch-test = golden.

## 2026-10-30 (recorded 2026-11-07) — Electrical repair at every corner (ASIC)

Plugin `asic/flow/openlane_plugin_riscv_cpu` v0.2: `RiscvCpu.AllCornerRepairDesignPostGPL/PostGRT` are OpenLane's design-repair steps with their corners taken from `DESIGN_REPAIR_CORNERS` (default: all STA corners). Timing repair stays on RSZ_CORNERS (TT+FF), while slew/cap/fanout repair sees SS, where slews are worst.

That aborted with RSZ-0090 at SS: the SRAM's pin max_transition (0.04ns) is unreachable. OpenRAM set the pin `max_transition`/`max_capacitance` to the edges of its characterization tables (1.25–40ps, 1.7–27.56fF), so they are not electrical limits. `asic/dmem_sram/macro/relax_lib_limits.py` writes a `.flow.lib` with only those 5 attributes raised to the design limits (0.75ns / 0.2pF), timing tables byte-identical, for implementation only. Standalone signoff STA (`corners.sh`) keeps the original liberty, so the macro pins remain a visible waiver until the macro is re-characterized.

Best config, `config_fp780_mc_erep40.json` (40%/30% slew/cap repair margins):

| Corner | Setup | Hold | Slew pins | Cap pins |
|---|---|---|---|---|
| TT | +0.078 | +0.228 | 0 | 61 |
| SS | −4.957 | +0.727 | 397 | 93 |
| FF | +0.846 | +0.050 | 0 | 21 |

Route DRC 0; 38 antenna nets.

What did not work:
- re-running design repair after antenna repair: TT −1.73, 87 antenna nets;
- lower GRT_ANTENNA_MARGIN (20/10): cap 51/46 but antennas 59/65;
- max wire length 400/300µm: cap 27→3 but TT −0.31/−1.14;
- the same plus post-GRT timing repair: TT −0.64 (350µm), −1.00 (300µm).

The remaining cap violators are ~10-load nets about a millimetre long. The fix is a floorplan/placement problem, not a flow setting.

## 2026-11-07 — FPGA: store-data lanes; synthesis retiming off by default

- **Store data:** `dmem.sv`'s per-lane write data is now the minimal byte mux (lane 0 = wdata[7:0]; bytes replicate; halfwords at `off`/`off+1`). Lanes without their byte-enable are never written, so they need no zeroing or gating. Memory contents are identical on every access (byte_we unchanged). Both cores and both configs are bit-identical; the single-cycle core's arch-test is still 39/44.
- **Measurement noise:** Vivado swings by several MHz on small RTL changes, so comparisons now use several builds.

| RTL / strategy / target | Fmax | FF |
|---|---|---|
| 3v, retime, 5.0ns | 179.8 | 551 |
| 3v, retime, 5.5ns | 181.4 | 517 |
| 3v, no retime, 5.0ns | 179.8 | 551 |
| 3w, retime, 5.0ns | 159.3 | 825 |
| 3w, retime, 5.5ns | 148.8 | 802 |
| **3w, no retime, 5.0ns** | **183.8** | 557 |
| 3w, no retime, 4.5ns | 178.8 | 566 |

Synthesis `-retiming` never helped and twice collapsed. It is now opt-in (`strategy=retime`). Store-data change: neutral to slightly positive (~180–184MHz band).

Limiters at 5ns (best build), all within 0.45ns:
1. EX forwarding → ALU → `result_mem` (−0.44);
2. dmem BRAM output → load_fmt → `wdata_wb` (−0.35);
3. forwarding → AGU → dmem address/data/WE (−0.27);
4. `pc_d` → imem address (−0.20).

## 2026-11-07 — Reset bug: first instruction executed twice (fixed); CoreMark-sized FPGA memories

**Bug.** In the default (ASIC) configuration, and in the pipelined core since its instruction register became a registered read, **instruction 0 executed twice after reset.**
- During reset the instruction register keeps loading `mem[pc]` with pc held at 0, so instruction 0 already sits in ID at release, and fetch loads it again from pc = 0 on the same edge.
- Found by tracing a one-writeback difference between the ASIC and FPGA parameter sets: a per-cycle writeback trace diff showed one extra `x2 = 0x82000` at cycle 3. It was invisible to every test because CoreMark's and arch-test's first instruction (`auipc sp`) is idempotent; a non-idempotent first instruction would have computed a wrong value. The FPGA configuration (BRAM output register) happened not to have it.
- **Fix:** `id_stale` (registered reset) bubbles the stale ID copy at ID/EX and blocks it from redirecting fetch.
- **New test** `tb_core_pipelined_reset`: (A) first instruction `addi x1,x1,1`, so x1 must be written exactly twice; (B) first instruction a JAL over an instruction that must never execute. It observes the writeback stream, so it works in both configs. It fails before the fix (x1 written 3 times) and passes after.
- CoreMark cycles and arch-test cycle counts are unchanged; both configs now retire identically (541,462 writebacks).

**CoreMark-sized FPGA build.** `fpga_top_pipelined` now holds CoreMark: `coremark.imem.hex` in a 16KB instruction memory and `coremark.dmem.hex` preloaded into a 16KB data memory. This uses the new `dmem.sv` `INIT_FILE` / core `DMEM_INIT_FILE`. CoreMark is 11.8KB of code; its data plus 8KB stack end ~9.6KB in, and the result/halt words at 0xFFC0–0xFFF8 decode to the top of the smaller memory. Previously the build was basic_test.hex in a 1KB imem with a 64KB dmem (16 RAMB36), which was neither runnable CoreMark nor a realistic Fmax measurement. The CoreMark testbench now preloads through the same parameter and, with FPGA_CFG=1, uses the 16KB/16KB sizes: CoreMark passes, 1,059,945 cycles.

**FPGA predecode registered.** With REG_OUT, the 3s predecode is now computed from the instruction BRAM's second port (same early address) into fabric flops sharing `instr_o`'s hold. Combinationally from `instr_o` it had been three LUT levels on the `pc_d` → imem address path.

## 2026-11-07 — FPGA runs the core at 180MHz from the 100MHz board clock

`fpga_top_pipelined` now generates the core clock with an MMCM (MMCME2_BASE, ×9 / ÷5 from the 100MHz oscillator, VCO 900MHz, **180MHz**; parameters `CLK_MULT`/`CLK_DIV`). Core reset is held until lock, then released through `rst_sync` on the core clock. Lint and simulation see the input clock passed through (`ifdef SYNTHESIS`).

Post-route, real board constraint (10ns input, derived 5.556ns MMCM clock): **setup WNS +0.003ns, hold +0.086ns, pulse width +1.528ns, 0 failing endpoints of 1845** (Vivado slow corner, -1 speed grade, MMCM jitter in the clock uncertainty). Utilization: 1214 LUT, 527 FF, 8 BRAM tiles, 1 MMCM.

With CoreMark preloaded, the image is a complete CoreMark build. Throughput: 0.9434 CoreMark/MHz × 180MHz = **≈170 CoreMark/s**.

Not yet observable on the board: there is no UART, so the score can't be read out. When CoreMark finishes, the core spins at its halt loop, and the LEDs freeze (`pc[11:9]` and the retire heartbeat stop).

## 2026-11-08 — Golden-model co-simulation against Sail

`bench/cosim/` compares core_pipelined's **architectural trace** with **Sail**, the official executable RISC-V specification and riscv-arch-test's reference model (`~/tools/riscv-sail`; Spike is not installed).
- **Our side** (`tb_cosim_core.sv`): every register writeback, logged at WB where it is in program order and x0 never appears, and every store as issued in EX (killed instructions never issue), with value masked to size.
- **Sail's side:** `--trace-instr --trace-gpr --trace-mem`, reduced to the same two streams by `compare_traces.py`, which reports the first divergence with Sail's instruction index, PC and disassembly.
- **Memory map:** `make_sail_config.py` derives Sail's config from its default RV32 configuration with our map: RAM 0x0–0x3FFFF and 0x80000–0x8FFFF, Sail's own RAM attributes, its ROM at 0x1000 dropped.
- **Stop address:** Sail stops at the ELF's `self_loop_pass` symbol (riscv-arch-test) or else the last self-loop (CoreMark's `portable_fini` loop). The first attempt stopped at the *last* self-loop for arch tests too, which is `self_loop_fail`, so passing runs never stopped.
- **Usage:** `run_cosim.sh [FPGA_CFG] [elf imem dmem]` for one program (default CoreMark); `run_cosim_arch.sh [FPGA_CFG]` for the arch-test sweep (one Verilator build; programs passed by plusarg, loaded at 1ns to avoid the time-zero `$readmemh` race).

**Results**
- **CoreMark:** 527,033 register writes and 16,184 stores match Sail exactly, in both parameter sets.
- **riscv-arch-test:** 39/44 match exactly in both parameter sets, with identical divergences. The 5 divergences are exactly the Misalign tests, each at its first word-crossing access:
  - `lh/lhu x, 0x3(..)` and `lw x, 0x1(..)` return 0 where Sail returns the crossing data;
  - crossing `sh/sw` are not performed, so the next load of that word differs.

  That is the documented scope decision (CLAUDE.md), now shown by the golden model to be the *only* behavioral difference on these programs.
- **The checker catches real bugs.** Run on `af66d2b` (before the reset fix), it diverges at register-write #1: Sail `addi x2,x2,0x570` (pc 0x4) → `x2=0x82570`, while the core repeats instruction 0's `x2=0x82000`. That bug had been invisible to every directed test, CoreMark's CRCs and arch-test signatures.

**Limits:** compares register and store streams, not loads, CSRs or timing; no traps/CSRs exist yet. Programs must follow this project's memory map. Next: random instruction streams (e.g. riscv-dv) through the same comparator.

## 2026-11-08 — Random-instruction co-simulation

`bench/random/gen_random.py <seed> <n_blocks> <out.S>` writes a random RV32I program that is guaranteed to terminate and stay in the memory map; `build_random.sh` assembles a batch (`link.ld`: code at 0x0, data at 0x80000). Each program is built to stress the pipeline:
- **Hazards:** results go only to x3–x15, so most instructions depend on a recent one (forwarding, load-use stalls).
- **Memory:** loads/stores of every size into a 4KB randomly initialized region through x31 (= 0x80800, so signed 12-bit offsets cover it). Within-word misaligned halfwords are included; word-crossing accesses never are.
- **Control:** forward branches of every type; bounded loops (x30 counter, backward branch); direct calls (`jal`/`ret`, return-address stack) and indirect calls (`la`+`jalr`).
- **Other:** lui/auipc with random immediates; known start values in every pool register.
- **Termination:** halt word at 0x8FFF8, then `self_loop_pass` (Sail's stop point).
- **Sweep:** `run_cosim_arch.sh` takes the directory with `IMEM_SECTIONS=.text DMEM_SECTIONS=.data`; `RTL_DIR` overrides the RTL for mutation testing.

**Does it catch real pipeline bugs?** Three injected bugs (scratch RTL copies), each against 50 random programs (600 blocks, ~3,400 register writes each):

| Mutant | Programs diverging | First divergence (rand_1000) |
|---|---|---|
| M1: load-use stall ignores rs2 | 50/50 | register write #431, `xor x9,x4,x7` |
| M2: no MEM-over-WB forwarding priority | 50/50 | register write #53 |
| M3: unsigned branch compare done signed | 50/50 | register write #162 |

**Full sweep:** 1,000 programs (seeds 1–1000, 1,500 blocks each), both parameter sets: **1000/1000 match Sail exactly in both**, 9,105,463 register writes and 1,385,891 stores compared per configuration, 0 divergences. With the mutants above each caught by every program, this is strong evidence that forwarding, the load-use stall, branch/JAL/JALR prediction and recovery, the return-address stack and every load/store width behave exactly as the ISA specifies (within the documented no-word-crossing scope).

## 2026-11-08 — core_pipelined split into stage modules (behavior-preserving)

`core_pipelined.sv` was one 1,253-line module, 758 lines of it comments. It is now wiring plus the memories, with one module per stage:

| Module | Contents |
|---|---|
| `cp_fetch.sv` | PC register, next-PC selection (EX redirect > ID prediction > pc+4), JAL/branch target adders, IF/ID PC |
| `cp_decode.sv` | decoder, static branch prediction, forwarding-select precompute (one-hot), ALU/branch decode, load-use stall, bubbles and `ex_killed`, ID/EX register |
| `cp_execute.sv` | forwarding, `ex_alu`, branch comparator, AGU, RAS check, flush and the registered redirect (`flush_d`, `flush_d2`, `predict_redirect_id_d`), load-format decode, EX/MEM register |
| `cp_ras.sv` | 8-entry return-address stack |
| `core_pipelined.sv` | stage wiring, `id_stale`, instruction memory, register file, data memory, load formatting and the MEM/WB register |

- **Testbench paths are unchanged.** The memories stay at the top level (`DUT.u_imem.mem`, `DUT.u_regfile.gen_regs[i].reg_inst.q_o`, `DUT.gen_dmem_ff.u_dmem.mem`), and every signal the testbenches observe (`reg_we_wb`, `flush`, `mispredict_ex`, ...) is still a top-level net with the same name.
- **Dead options removed:** `ONEHOT_RF` (one-hot register read, stage 3q) and `LATCH_RF` (latch register file, stage 3r) had been off in every configuration since they were measured. They are deleted along with `clk_gate.sv`, the imem one-hot outputs and the two latch exploration configs. `regfile_oh.sv` becomes `regfile_pipelined.sv`: flip-flops or LUTRAM, with the same binary read and bypass, and `tb_regfile_pipelined` checks both modes against `regfile.sv`. The results of those experiments remain in the 2026-10-28 entries.
- **History comments:** archived verbatim, in file order, with the line of code each annotated, in `docs/core_pipelined_history.md`. The new modules keep short functional comments.

**Verification (both parameter sets unless noted).** Everything matches the pre-refactor RTL exactly:
- Lint: clean under `-Wall`.
- Unit and core testbenches: all pass, including `tb_core_pipelined_reset` and the SRAM-backed load/store and misalign tests.
- CoreMark: 1,059,945 cycles, CRCs pass.
- riscv-arch-test: 39/44, every test's result and cycle count identical to the golden.
- Sail co-simulation: CoreMark 527,033 register writes and 16,184 stores match; arch-test 39 match, with the same 5 Misalign divergences.
- Random co-simulation: the same 1,000 programs, 1000/1000 match in both configurations.

**FPGA, post-route (Vivado):**

| Build | Before | After |
|---|---|---|
| Board, 180MHz MMCM | WNS +0.003, 1214 LUT / 527 FF | **WNS +0.005, 1206 LUT / 521 FF** |
| 5ns exploration | 185.3MHz, 1266 LUT / 556 FF | 177.4MHz (−0.674), 1251 LUT / 565 FF |

The board build still closes 180MHz. The exploration number dropped by 8MHz on a netlist that is logically the same; that is in line with the placement swings recorded on 2026-11-07, and it is not the shipping configuration.

## 2026-11-08/09 — ASIC signoff of the refactored core (step 4)

**Frequency policy (decided with the user, 2026-11-09).** Datasheet practice: the *guaranteed* frequency is the one that closes setup at the slow corner (SS 100°C 1.60V), with hold clean at every corner; the typical-corner (TT) frequency is reported separately and labelled "typical". 200MHz stays the TT design target (`config_typ200.json`); `config.json` is now the all-corner signoff configuration.

**Signoff config** (`asic/core_pipelined/config.json`): the 780² multi-corner/all-corner-repair setup of `config_fp780_mc_erep40.json`, plus:
- CLOCK_PERIOD 10.5ns;
- `RUN_HEURISTIC_DIODE_INSERTION`;
- Magic and KLayout DRC switched back on;
- the new stage-module file list.

Run `runs/sweep_hdi`:

| Check | Result |
|---|---|
| Setup | SS **+0.153**, TT +2.885, FF +3.67 (ns) |
| Hold | TT +0.21, SS +0.70, FF **+0.060** |
| LVS | clean (0 device / 0 net differences) |
| KLayout DRC / route DRC | 0 / 0 |
| Magic DRC (on the real GDS) | 0 outside the SRAM macro; 2,832,939 inside it |
| Slew/cap/fanout vs library limits | 0 on standard cells at all three corners; 12/17/17 on SRAM pins |
| Antenna | **3 nets** (1.07×, 1.37×, 1.77× the 400 ratio, all met1) |
| Area | 0.61mm² die; 169.8k µm² std cells (11,191 of them antenna diodes) + 190.7k µm² SRAM |
| Power (TT, 95MHz) | 19.1mW |

**Guaranteed: ≈95MHz (10.5ns, SS). Typical: 200MHz target** — TT closes at 5ns within run-to-run noise (+0.078 pre-refactor, −0.19/−0.24 on two post-refactor layouts whose worst paths differ).

Findings along the way:
1. **The nwell.4 "real DRC" items are not real.** The 424 (now; 488 on 2026-10-25) nwell.4 errors outside the macro appear only with `MAGIC_DRC_USE_GDS=false`, which checks the DEF-derived view. Tap cells are present every 25.76µm in every row, yet every n-well stripe in each check tile was flagged. Re-running only `Magic.DRC` on the streamed GDS (`python3 -m openlane.steps run --id Magic.DRC` with `MAGIC_DRC_USE_GDS=true`, on the run's own state) gives **0 violations outside the macro** on both the 5ns layout and the signoff layout. Magic reports errors while reading the macro GDS (the cell-overlap and unknown-layer warnings from 2026-10-25) but completes the check. Every remaining violation is inside the OpenRAM macro: the standard compiler-qualified-macro waiver.
2. **Slew/cap: library limits versus OpenLane's targets.** OpenLane checks against MAX_TRANSITION_CONSTRAINT 0.75ns and MAX_CAPACITANCE_CONSTRAINT 0.2pF. These are margins: the sky130_fd_sc_hd libraries' own `default_max_transition` is 1.5ns at every corner, and pin max_capacitance is per cell. `asic/core_pipelined/lib_limits_sta.sh <run>` re-runs OpenSTA on the routed netlist and parasitics with only the library limits. The signoff layout has **zero** standard-cell violations at TT, SS and FF. Against OpenLane's targets it still shows SS slew 1131, cap 92/136/45 (TT/SS/FF). These are the register-file read-select nets: `buf_8` drivers over ~1mm with 6–8 diodes each, all inside the library limits. Both numbers are recorded; the library one is the electrical signoff.
3. **Antenna: heuristic diode insertion is the lever, with a load cost.** Pre-route diode insertion on nets longer than 90µm: 33 → 3 antenna nets. 60µm: 3 nets, SS −0.149. 45µm: 0 nets but SS −0.248 at 10.5ns. At 11ns the same config came out *worse* (SS −0.395, FF hold −0.018, 1 net), because placement noise with ~11k diodes exceeds the 0.5ns of extra period. The 3 remaining nets are the one open signoff item; the fix needs post-route antenna repair with ECO rerouting, which the Classic flow lacks.
4. **Tested and reverted:** registering the RAS top (`top_q`, exact, verified by Sail on 1,000 programs) to take the 8:1 stack read out of the fetch path. At 5ns TT it went −0.194 → −0.242: the worst path just moved to EX forwarding → ALU → `result_mem`. Higher placement density (0.60 and 0.70 at 780²) didn't help slew/cap; 0.70 broke SS setup.

Still open: the 3 antenna nets; SS liberty for the SRAM macro (TT-only, so SS numbers on SRAM paths are TT-derived); the MACROS-variable migration (would black-box the macro properly in Magic).

## 2026-11-10 → 19 — Real SRAM timing: SPICE characterization of the data-memory macro (task #19)

**Why.** The OpenRAM macro `sky130_sram_1kbyte_1rw1r_32x256_8` ships with a single liberty file, `TT_1p8V_25C`. That is not foundry or IP-vendor data. SkyWater's open PDK has no qualified SRAM compiler, and these macros were generated by OpenRAM (UCSC). Its own generation log (June 2021, v1.1.15) says `Analytical model enabled`, so even the TT numbers were estimates. Every ASIC timing number in this project, SS and TT, used that file. (The vendor this was meant for also changed: Efabless/chipIgnite shut down in early 2025, and ChipFoundry.io, wafer.space and a Cadence-run SKY130 shuttle are the successors. CLAUDE.md's ASIC section needs updating.)

**Method.** OpenRAM 1.2.50's standalone `sram_char.py` was run on the published netlist with ngspice 45 and the installed sky130A transistor models (SPICE simulation, analytical model off), once per STA corner:
- TT 1.80V 25°C;
- SS 1.60V 100°C;
- FF 1.95V −40°C.

Everything to reproduce it is in `asic/dmem_sram/char/` (`run_char.sh`, the per-corner configs, `make_wrapped_netlist.py`, `openram_fixes.patch`, and the pinned commits of OpenRAM and `sky130_fd_bd_sram`). The results are `asic/dmem_sram/macro/*_{TT_1p8V_25C,SS_1p6V_100C,FF_1p95V_n40C}.spice.lib`; the original file is untouched.

**What had to be fixed to get a single valid simulation** (each one, unfixed, makes every simulation "fail" at any clock period, which reads as a too-slow SRAM):
1. **PDK bug: the legacy device alias.** The bitcell uses `sky130_fd_pr__special_pfet_pass`. The PDK renamed it `special_pfet_latch` in 2023 and kept the old name as an alias, but the alias's instance line puts the subckt name after the parameters, which ngspice rejects ("unknown subckt"). It aborted after ~30 minutes of netlist flattening, before the transient began, which is why every early attempt "failed" at 10, 20 and 40ns. Fix: use the current name in our netlist copy (what the alias resolves to).
2. **Hierarchy.** OpenRAM 1.2.x probes bitcells through a `capped_replica_bitcell_array` level the 2021 netlist doesn't have. Fix: a device-free wrapper subckt.
3. **Sense-enable probe.** In this netlist `s_en0`/`s_en1` are ports of the bank, so `xbank0.s_en0` isn't a node. Fix: each port renamed and tied to an internal net through a 0V source (an ideal short).
4. **Trimming.** The full 8,192-cell array ran at about 2ns of simulated time per 25+ minutes, i.e. 30+ hours per 150ns characterization simulation and weeks per corner. OpenRAM's own default flow (`trim_netlist`) simulates only the cells on the accessed wordline and bitline; `sram_char.py` forces that off, and its trim patterns don't match this netlist's net names. The same rule was applied by name: row 127 + column 63, the probed cell, both ports, 191 of 8,192 cells kept. Setup went from 30 minutes to seconds, and each simulation took about 15 minutes. Leakage power from the trimmed netlist under-counts and is not used.
5. **OpenRAM bugs** (`openram_fixes.patch`):
   - `fake_sram` has no `width`/`height`/`drc_errors`/`lvs_errors`, so the .lib writer crashed at the end. The FF run lost its first complete result this way. Fix: these attributes, with the LEF size, so the area is 190,712.55µm² as before. The writer path was then proven with a stubbed smoke run in seconds before re-running.
   - `sram_char.py` calls `print_time` without importing it.
   - `delay.find_feasible_period` loops forever when one port needs more than the starting guess (port 1 at SS: port 0 resets the period to 10ns, port 1 pushes it to 20ns, repeat). Fix: the starting guess is overridable (`OPENRAM_FEASIBLE_PERIOD`, default 10); SS ran with 20.
   - `sram_char.py` also misspells `nominal_corner_only`. Harmless here, because each config pins its exact corner with `use_specified_corners`; without that, OpenRAM characterizes its own default corner set.

Operational notes: about 29–31 hours of compute per corner. The Windows host repeatedly slept ("Application API" sleeps in the evening, plus unattended maintenance wakes that go back to sleep after ~3 minutes; the AC sleep timer was already Never), which stretched the wall-clock time to about 9 days. Runs were detached (`setsid nohup`) with persistent temp directories after one batch died with its session.

**Results, port 0 (the port our design uses; port 1 is tied off):**

| | Old .lib (TT, analytical) | TT, SPICE | SS, SPICE | FF, SPICE |
|---|---|---|---|---|
| Minimum period | 1.791ns | **5.605ns** | **14.375ns** | **3.491ns** |
| clk → dout0 (light → heavy load) | 0.339–0.484ns | 1.81–2.64ns | 2.98–4.78ns | 1.20–1.61ns |
| dout0 slew | 0.002–0.016ns | 0.20–0.71ns | 1.04–3.61ns | 0.07–0.29ns |
| addr/din setup | 0.103ns | 0.090ns | 0.181ns | 0.066ns |

The old file was 3× optimistic on the minimum period and 5× on clock-to-out, and its output slews were physically implausible. OpenRAM's "minimum period" is conservative by definition: a period fails once the read delay degrades more than 5% from the relaxed value, not only when data is wrong. At SS the SRAM's output slew exceeds the standard-cell library's own 1.5ns limit, so its output drive is genuinely weak.

**Effect on the chip**, re-timed on the committed signoff layout (`runs/sweep_hdi`, 10.5ns) with the real SRAM files, sweeping the clock period in OpenSTA. The script reproduces OpenLane's own numbers exactly with the old file.

| Corner | Setup met from | ≈ Fmax |
|---|---|---|
| FF | ~5.9ns | ~170MHz |
| TT | ~10.5ns | **~95MHz** |
| SS | ~21.7ns | **~46MHz** |

At every corner and period the worst path starts at `u_dmem_macro/dout0[31]`, and slack improves only 0.5ns per 1ns of period. That is the half-cycle read: the SRAM is clocked on the falling edge (`dmem_sram.sv`), so clock-to-out plus the load-format AND-OR must fit in half a period. `dout0` also drives about 44fF, beyond the characterized 27.56fF, with a 1.8ns slew at TT. The 5ns (200MHz-target) layout is at −2.5ns at TT with the real data, i.e. ≈133MHz. OpenSTA does not flag the macro's own `minimum_period` arc, so that limit must be checked by hand.

**Corrections to earlier claims.** The 2026-11-09 "guaranteed ≈95MHz / typical 200MHz" figures rested on the analytical SRAM file. With real SRAM timing, the current design is ≈46MHz guaranteed and ≈95MHz typical, and the SRAM read path, not our logic, limits every corner. Task #12 (memory architecture) is therefore open again:
- buffer `dout0` at the macro, which is cheap and behavior-neutral;
- give the read a full cycle (rising-edge SRAM clock, capture next cycle; load-use penalty 1 → 2 cycles), the standard fix; the SRAM's own minimum period then becomes the limit: ≈178MHz TT, ≈70MHz SS;
- a different memory.

## 2026-11-19 — SRAM read path fixed: LOAD_FMT_WB (task #12)

**Change** (`core_pipelined` parameter `LOAD_FMT_WB`, enabled in `asic_core_pipelined_top`; default 0 elsewhere, cycle-identical to before):
- **MEM:** the data memory's raw word goes straight into a flop at the end of MEM (`g_fmt_wb.word_wb`), with nothing between the SRAM's `dout0` and it. That half-cycle path now holds only the SRAM's clock-to-out.
- **WB:** `load_fmt` (lane select, sign/zero extension) moves to WB, which has a full cycle before the register-file write.
- **Forwarding:** the MEM/WB bypass into EX uses a registered copy of the non-load result (`result_wb`), so the moved AND-OR is not on EX's critical path. Loads are never forwarded from WB; a simulation assertion checks this, counting only real (non-bubble) instructions in EX.
- **Stall:** `cp_decode`'s load-use stall also covers a matching load in MEM (`stall_mem`). A load's immediate consumer stalls 2 cycles, one instruction later 1, and the value arrives through the register file's write-through bypass.

**Bug found in bring-up.** The Sail random co-simulation diverged after `lw x14; jal …`. A trace showed that `stall_mem` (load now in MEM, JAL in EX) held a wrong-path instruction in ID during the one-cycle `predict_redirect_id_d` squash window. The hold dropped the correct fetch behind it, the wrong-path `bgeu` escaped into EX, and it "mispredicted" the core away from the call. In the old design a stall needed a load in EX, which can never coincide with that window, because EX then holds the redirecting instruction. Fix: `stall_mem` is suppressed when ID's instruction is being squashed (`predict_redirect_id_d`, `flush_d`, `flush_d2`, `id_stale`).

**Test gap found and closed.** That buggy build "passed" `tb_coremark_pipelined`: the bad load corrupted CoreMark's seeds, so it ran an unrecognized configuration, reported `err = 0`, and gave different CRCs (0xdbf8…). The testbench now also requires the exact performance-run CRCs (crclist 0xe714, crcmatrix 0x1fd7, crcstate 0x8e3a, 1 iteration). Checked by rebuilding with the fix removed: it now FAILS.

**Verification** (both FPGA_CFG parameter sets):
- `LOAD_FMT_WB=0`: unit/core regression passes, arch-test identical to golden (results and cycles), CoreMark 1,059,945 cycles.
- `LOAD_FMT_WB=1`:
  - arch-test 39/44, the same pass/fail set;
  - Sail co-simulation: CoreMark (527,033 register writes and 16,184 stores) and arch-test (39 match + the 5 by-design Misalign) both match, and all 1,000 random programs match;
  - the SRAM-model load/store and misalign tests pass;
  - the WB-forwarding assertion never fired.
- Cost: CoreMark **1,088,374 cycles, 0.919 CoreMark/MHz** (was 0.943, −2.6%).

**ASIC** (`runs/lfw_6ns_ss`, `config.json`: 6ns implementation, 780², multi-corner, heuristic diodes):
- **Which SRAM liberty the flow uses.** OpenLane can give the macro only one liberty (`EXTRA_LIBS`). Putting the per-corner files in `LIB` instead makes Yosys pass the SRAM to ABC, which segfaults. With the TT file in the flow (run `lfw_6ns`), 19 standard-cell pins at SS exceeded 1.5ns. All were on `dout0` nets, which the SRAM drives with a 1–3.6ns slew at SS, and repair never saw it. The flow now uses the **SS** SPICE liberty (`*.spice.flow.lib`, pin limits relaxed as before). Electrical repair then buffers those nets, at the price of pessimistic in-flow TT timing on SRAM paths. That only means OpenLane exits on deferred TT setup errors; real per-corner timing comes from `period_sweep.sh`.
- **Signoff (real per-corner SRAM liberties, `period_sweep.sh` / `lib_limits_sta.sh`):**

| Corner | Layout setup met from | SRAM minimum period | Limit |
|---|---|---|---|
| TT | ~5.55ns (+0.046 at 5.6) | 5.605ns | **5.605ns ≈ 178MHz** |
| SS | ~11.3ns (+2.95 at 14.375) | 14.375ns | **14.375ns ≈ 69.6MHz (guaranteed)** |
| FF | < 4.5ns | 3.491ns | ≥ 222MHz |

  - Hold is met at all corners (FF +0.080).
  - LVS clean; KLayout and route DRC 0; 3 antenna nets.
  - **0 standard-cell slew/cap/fanout violations against library limits at TT/SS/FF.**
  - The remaining SRAM-pin entries are the macro liberty's own 0.5ns pin `max_transition` (OpenRAM's default) against its own characterized output slew (1.04ns minimum at SS): a self-inconsistent limit inside the macro file, waived.
- **Before/after**, with the same real SRAM liberties: typical **≈95 → ≈178MHz**, guaranteed **≈46 → ≈69.6MHz**. CoreMark/s ≈ 0.919 × f: **≈164 typical, ≈64 guaranteed** (was ≈90 / ≈43).
- At SS and TT the SRAM's own minimum period is now the limit. At SS the next limiter would be the EX ALU path (`result_mem[31]`, ≈11.3ns).
- Next: the 3 antenna nets; Magic DRC on the new GDS (expected clean outside the macro, as before); a faster or different memory if more speed is wanted.

## 2026-11-21 — Signoff loose ends on the LOAD_FMT_WB layout

- **Magic DRC on the real GDS** (`Magic.DRC`, `MAGIC_DRC_USE_GDS=true`, rerun on `runs/lfw_6ns_ss`'s own state): 2,832,939 violations, **all inside the OpenRAM macro**, **0 outside**. Same as the earlier layouts: the compiler-qualified macro is waived, and our logic is DRC-clean in Magic as well as KLayout.
- **Antenna** (3 nets on the committed layout, ratios 2.99× / 1.71× / 1.41× of 400):

  | Run | Heuristic diode threshold | Antenna nets | TT setup at 5.6ns | SS setup at 14.375ns | FF hold |
  |---|---|---|---|---|---|
  | `lfw_6ns_ss` (committed) | 90µm | **3** | **+0.046** | +2.951 | +0.080 |
  | `lfw_ant60` | 60µm | 2 | −0.128 | +2.704 | +0.082 |
  | `lfw_ant45` | 45µm | 2 | −0.116 | +2.742 | +0.081 |

  One fewer net costs ≈0.13ns at TT, ≈2% of the typical frequency (TT is already at the SRAM's own 5.605ns limit). That is not worth it, so the committed layout stays.

  **Open:** the remaining fix is post-route antenna repair on just those nets (OpenROAD `repair_antennas` with ECO rerouting, or explicit diodes on the three nets), which the Classic flow doesn't do. It has to be done before any tapeout.
- **Tooling note:** two of this session's wait loops hung because `pgrep -f <pattern>` matched the loop's own command line (the same pitfall as `pkill -f` earlier). Use `pgrep -x <name>` or PIDs.

## 2026-12-20 — M extension step 2: hardware multiply in the pipeline (task #21)

What was built (design: docs/m_extension_design.md, including its "as built" section):

- **Decode:** `cp_decode` recognizes MUL/MULH/MULHSU/MULHU (funct7 `0000001`, funct3[2] = 0) and derives a_signed, b_signed and hi. `mul_ex` is bubbled and killed like `mem_read_ex`. The load-use stall covers "multiply in EX" too.
- **Execute:** `mul_unit` stage 1 takes its own copy of the forwarded operands (`keep_fwd`/`keep_reg` copies 4/5, in both configurations).
- **Result:**
  - FPGA (`LOAD_FMT_WB=0`): the product replaces `result_mem` on the way into MEM/WB.
  - ASIC (`LOAD_FMT_WB=1`): the final add is in WB (`FINAL_LATE`), and the product enters the formatter's non-load input there.
- **New simulation assertions:** a multiply is never forwarded from MEM; with `LOAD_FMT_WB`, neither a load nor a multiply is forwarded from WB.
- **Tooling:**
  - `sw/coremark/build.sh` (reproduces the committed rv32i image byte for byte; builds rv32im);
  - `tb_coremark_pipelined` takes `IMEM_HEX`/`DMEM_HEX`;
  - `riscv-arch-test-config/rv32im/` (the UDB config needed Zmmul declared; Sail's config needed M enabled);
  - `RANDOM_EXT=mul` / `MARCH=rv32im` for the random generator (multiply chains whose product the next ALU op, multiply, store or branch uses; default output unchanged per seed);
  - `tb_mul_unit -GLATE=1`.

Verification (all four FPGA_CFG × LOAD_FMT_WB configurations unless noted):

- **Nothing changes without multiplies:**
  - rv32i CoreMark cycle-identical (1,059,945 / 1,088,374);
  - arch-test identical to golden;
  - unit/core regression passes.
- **riscv-arch-test M:** mul, mulh, mulhsu, mulhu PASS. div/divu/rem/remu fail as expected (no divider yet).
- **Sail co-simulation:**
  - CoreMark rv32im (built `-mno-div`: hardware multiply, library divide) matches exactly: 245,961 register writes, 15,990 stores;
  - 300 multiply-heavy random programs, 0 divergences.
- **Mutation:**
  - multiply removed from the EX stall: the MEM-forward assertion fires, and with assertions compiled out the Sail comparison diverges at a `mul` that consumes the previous `mul`'s product;
  - multiply removed from the second stall cycle (`LOAD_FMT_WB`): the WB-forward assertion fires.
- **`tb_mul_unit`:** 200,784 checks pass, `LATE` = 0 and 1.

Results:

| | RV32I before | rv32im (library divide) |
|---|---|---|
| FPGA config CoreMark/MHz | 0.943 | **2.328** (429,513 cycles) |
| ASIC config CoreMark/MHz | 0.919 | **2.140** (467,192 cycles; multiply consumer waits 2) |

- **ASIC layout** (`runs/mext_mul2`, period_sweep with the per-corner SRAM libs):
  - Die grown to 860×860µm (0.740mm², was 0.608); the SRAM stays top-left (`macro_placement_fp860.cfg`).
  - Standard cells 269,840µm² (was 176,912; +93k for the multiplier, its operand copies and buffering — more than double the doc's ≈40k estimate).
  - **TT:** setup met from ≈5.64ns, so **≈177MHz typical**, 35ps short of the SRAM's own 5.605ns (178.4MHz).
  - **SS:** +3.32ns at 14.375ns, so **≈69.6MHz guaranteed, unchanged** (SRAM-limited).
  - FF hold +0.089.
  - CoreMark/s ≈ 2.140 × f: **≈379 typical (was ≈164), ≈149 guaranteed (was ≈64).**
- **ASIC signoff checks:**
  - LVS clean; KLayout DRC 0; route DRC 0.
  - 2 antenna nets (was 3).
  - 0 standard-cell slew/cap/fanout violations against library limits at TT/SS/FF (the 72 SS entries are the SRAM liberty's own self-inconsistent pin limit, as before).
  - Magic DRC (the in-flow DEF view): 467 outside the macro, all nwell.4 — the known DEF-view artifact (424–488 on earlier layouts, 0 when re-checked on GDS). The GDS-mode re-check has not been rerun on this layout.
- **Routing:**
  - At 780µm placement failed at density 0.50 (59.6% needed).
  - At density 0.62 global routing failed on congestion.
  - So the die grew and density stays 0.50.
- **FPGA** (Arty A7-35T, -1, Vivado post-route, full board build): **160MHz** (MMCM 8/5, was 9/5 = 180), WNS +0.002ns / WHS +0.061ns; 1,314 LUTs / 551 flops / 4 DSP48 / 8 BRAM tiles (was 1,214 / 527 / 0 / 8). CoreMark/s ≈ 2.328 × 160 ≈ **372** (was ≈170).

How the timing problems were found and fixed (each from a real routed report):

1. **FPGA:**
   - One 33×33 `*` became four DSPs chained in a cycle (−2.0ns at 180MHz). Fix: four independent 17×17 products.
   - Then forwarding LUTs 2.2ns of routing from the DSP column (−0.85). Fix: a multiplier-only forwarding copy on the FPGA too.
   - The miss then moved to the unchanged ALU path (−0.82, 64% routing). Synthesis retiming made it worse (−1.85).
   - At 170MHz the fabric sum was the limit (−0.29). Fix: 2 adds instead of 3.
   - Finally the forwarded operand into the DSP inputs: ≈164MHz.
2. **ASIC:**
   - The die and density changes above.
   - Then TT 6.48ns, worst path `r11_q` → stage 2 + KS + result mux → `fwd_wb`. Fix: final add in WB (`FINAL_LATE`).
   - Then 5.64ns, worst path forwarded operand → tiles → 3 CSA layers → `r11_q`. Moving one layer to MEM made it 6.06 (operand fan-out dominates), so it was reverted.

Open: TT is 35ps short of the SRAM limit (operand fan-out in the multiplier's EX half: duplicating the operand copies per tile group is the obvious next step); the 2 antenna nets; the GDS-mode Magic DRC re-check; the divider (step 3, task #22).

## 2026-12-20 — M extension step 3: divider; FPGA runs the ASIC pipeline (task #22)

Design: docs/m_extension_design.md, "Divide: as built". `div_unit` does radix-2 long division on magnitudes: 36 cycles, signs applied at the end. One special case is needed (a zero divisor keeps the all-ones quotient positive); −2³¹ ÷ −1 comes out right by itself.

**Integration:**
- The divide's single cycle in EX starts the divider and continues as a bubble.
- `stall` (load-use OR `div_hold`) freezes fetch and decode until done.
- The result and rd are injected into EX/MEM.
- The next instruction takes the result from the WB bypass.
- That replaces the planned hold-in-EX, which needed an enable on ~200 ID/EX data flops.

**FPGA build** (decided with the user): `LOAD_FMT_WB=1`, the rv32im CoreMark image. The board is now cycle-exact with the ASIC configuration: CoreMark cycles are identical for FPGA_CFG 0/1 at the same LOAD_FMT_WB. Only leaf blocks differ (BRAM vs SRAM, DSP vs gate multiplier, adder style).

**Verification** (all four FPGA_CFG × LOAD_FMT_WB configurations):
- riscv-arch-test M 8/8; RV32I 39/44, the same five by-design Misalign failures.
- Sail co-simulation matches:
  - full rv32im CoreMark (5 hardware divides; 245,889 register writes, 15,990 stores);
  - 300 random programs with multiplies and divides (`RANDOM_EXT=mul,div`: divide by zero and by −1, dependent use, fed by a load, killed on the wrong path);
  - 150 RV32I-only random programs.
- rv32i CoreMark cycle-identical (1,059,945 / 1,088,374).
- `tb_div_unit`: 41,024 checks, both adder styles, back-to-back divides.
- **Mutants:**
  - hold released at done instead of after it: 10/10 programs diverge;
  - divide not masked at start: 10/10 diverge (an extra register write).

**CoreMark/MHz:** 2.141 (both builds now; 467,159 cycles). The LOAD_FMT_WB=0 configuration gives 2.328.

**Timing fix found on the way:**
- With the divider added, ASIC TT went from 5.64 to 6.29ns. Growing the die to 900µm changed nothing (same path, −0.695 vs −0.682), so it was logic, not placement.
- The path was the branch comparator's behavioral `a < b`: ABC built it as an `or4_1` chain, and at SS the path went from ≈11 to ≈13.5ns.
- Fix: `a < b` = the borrow out of `a + ~b + 1` on `ks_adder` (log-depth by construction).
- Then SS +2.62ns at 14.375, TT 6.05ns.

**ASIC** (`runs/mext_div2`, 900×900µm = 0.810mm², standard cells 294,689µm², utilization 62%):

| Corner | Layout setup met from | SRAM min period | Limit |
|---|---|---|---|
| TT | ≈6.05ns | 5.605ns | **≈165MHz typical** (layout) |
| SS | ≈11.75ns (+2.62 at 14.375) | 14.375ns | **≈69.6MHz guaranteed** (SRAM, unchanged) |
| FF | < 5.6ns | 3.491ns | — |

- Hold met at all corners (FF +0.079).
- TT violators: 39 `r11_q` endpoints (the multiplier's EX half: forwarding select → operand mux → ≈1.2ns of buffer tree → tiles) and 1 instruction-register endpoint.
- Signoff checks: LVS clean, KLayout and route DRC 0. Magic DRC (in-flow DEF view) shows 486 outside the macro, all nwell.4, the known artifact.
- **Regressions vs step 2:** 8 antenna nets (was 2), and 1 standard-cell max-cap violation at SS (was 0).
- CoreMark/s ≈ 2.141 × f: **≈353 typical, ≈149 guaranteed**.

**FPGA** (Arty A7-35T, 160MHz board build): WNS +0.007 / WHS +0.085ns; 1,587 LUTs / 821 FFs / 8 BRAM tiles, DSPs as step 2. CoreMark/s ≈ 2.141 × 160 ≈ **343**.

**Open:**
1. **TT back to the SRAM limit:** split the multiplier's operand copies so each drives half the tiles; this needs `mul_unit` ports for the second copy.
2. The 8 antenna nets and the SS max-cap net.
3. The GDS-mode Magic DRC re-check.

## 2026-12-20 — ASIC typical frequency back to the SRAM limit; gate-level simulation

**Multiplier operand fan-out.** The TT limit after the divider (6.05ns, ≈165MHz) was the multiplier's EX half. A forwarding-select flop drove the mux for all 32 bits of an operand copy, and each operand bit drove ~33 gates. Two fixes, each measured on a full layout:

| Layout | Change | TT slack at 5.605ns | SS slack at 14.375ns | Antenna nets | Std cells (µm²) |
|---|---|---|---|---|---|
| `mext_div2` | (baseline: divider) | −0.442 | +2.62 | 8 | 294,689 |
| `mext_cp2` | second operand copies: each copy feeds half the tiles (`mul_unit` `a2_i`/`b2_i`; the divider takes the second copies) | −0.155 | +3.08 | 3 | 295,224 |
| `mext_bsel` | forwarding selects registered once per byte (`keep_fwd` `NSEL=4`; 16 `keep_reg` instances, `COPY` 8..23, so synthesis can't merge them) | **+0.011** | **+3.14** | 5 | 296,715 |

- `mext_bsel`: **typical ≈178MHz again** (the SRAM's 5.605ns is the limit, the layout meets it) and **guaranteed ≈69.6MHz** (SRAM-limited). Hold met at all corners (FF +0.028). **0 standard-cell slew/cap/fanout violations against library limits at TT/SS/FF** (`mext_cp2` had one net 5% over at SS). LVS clean, KLayout and route DRC 0.
- CoreMark/s ≈ 2.141 × f: **≈381 typical, ≈149 guaranteed** (RV32I baseline ≈164 / ≈64).
- Verification rerun on this RTL (all four configurations): arch-test M 8/8 + RV32I 39/44, Sail co-simulation of CoreMark rv32im and 450 random programs, rv32i CoreMark cycle-identical, both divider mutants caught. The FPGA build is unaffected (`DUP_CRITICAL=0`: no copies).
- **Antenna:** 5 nets, all marginal (ratio 1.12–1.61× of 400). An experiment with `GRT_ANTENNA_MARGIN` 100 (on `mext_cp2`'s RTL) made it worse: the repair inserted 0 diodes and left 8 nets. The margin stays at 50. The remaining fix is post-route diodes on the specific nets (task #13).
- **Magic DRC on the GDS** (`mext_cp2`, `MAGIC_DRC_USE_GDS=true`): **0 outside the SRAM macro** (2,832,675 inside, the waived compiler macro). Magic's "fatal error" at the end is its usual complaint about reading the macro's GDS cells; the check completes.

**Gate-level simulation** (`bench/gls/run_gls.sh <run> [prog.S] [cycles]`):
1. Re-runs OpenLane's own `Yosys.Synthesis` step (the run's config and input state) with the program as the ASIC top's instruction ROM.
2. Turns the sky130 cells into plain logic from their liberty functions (`read_liberty`, flatten). Verilator can't simulate the PDK's UDP cell models, and Icarus isn't installed.
3. Runs the netlist in lockstep with the RTL: `pc_o` and `retired_o` every cycle, and both data memories word by word at the end.

Results:
- **`m_ext_check.S`:** 200 iterations of all 8 M ops on xorshift operands; every 8th iteration uses a divisor of 0, −1 with −2³¹, or a small negative. Every result is stored and folded into a branch-tested checksum. 80,000 cycles, 27,043 register writes, 196 data words: **0 mismatches**; both copies end in the final loop.
- **The checks catch errors:**
  - a planted divider bug on the RTL side (remainder sign from the divisor) mismatches at cycle 212;
  - `GLS_SELFTEST=1` (netlist reset two cycles late) mismatches at cycle 3.
- The post-layout netlist (`mext_cp2`, built-in 39-instruction program) also matched for 400 cycles. That needs the fill/tap/decap/diode cells stripped first; the pre-layout synthesized netlist is what the script uses.

**Found on the way — a tapeout gap:** `asic_core_pipelined_top` hard-codes a test program (`diverse_opcodes.hex`, 256-word ROM) and exposes only `pc_o`/`retired_o`. That's fine for sizing the layout, but a real chip needs a loadable instruction memory (for example, written through Caravel's management bus) and some data I/O.

## 2026-12-20 — Post-route antenna repair: electrical signoff clean (task #13)

OpenLane's Classic flow repairs antennas only on the global routes (`OpenROAD.RepairAntennas`). A few nets come out of detailed routing with longer metal than estimated and stay in violation (5 marginal nets on `mext_bsel`; 2–8 on earlier layouts). A larger `GRT_ANTENNA_MARGIN` made it worse (see the previous entry).

**Fix:** `RiscvCpu.DetailedRoutingAntennaRepair` (plugin 0.4.0, `drt_antenna.tcl`), substituted for `OpenROAD.DetailedRouting`. It runs OpenLane's detailed routing, then loops up to `DRT_ANTENNA_REPAIR_ITERS` (5) times:
- `check_antennas`;
- `repair_antennas` (diodes on the remaining nets, using the detailed routes);
- an incremental `detailed_route`.

That's the loop OpenROAD-flow-scripts runs after detailed routing. Prototyped first on `mext_bsel`'s routed database: 5 diodes, re-route converged 275 → 0 DRC violations, 0 antenna nets.

**`runs/mext_ant`** (same RTL as `mext_bsel`), the signoff layout:
- Antenna 5 → **0** in one round (+12µm² of diodes; standard cells 296,727µm²).
- Timing unchanged: TT +0.011ns at 5.605 → **≈178MHz typical**; SS +3.136ns at 14.375 → **≈69.6MHz guaranteed** (both SRAM-limited); hold met at all corners (FF +0.028).
- **LVS clean; KLayout DRC 0; route DRC 0; illegal overlap 0.**
- **Magic DRC on the GDS: 0 outside the SRAM macro** (2,832,675 inside, the waived compiler macro).
- **0 standard-cell slew/cap/fanout violations against library limits at TT/SS/FF.** The 71 SS slew entries are the SRAM liberty's own self-inconsistent pin limit, as on every layout.

The layout now has no known physical or electrical signoff violations outside the compiler macro. What a tapeout still needs is architectural: a loadable instruction memory and I/O for `asic_core_pipelined_top`, then the Caravel `user_project_wrapper`.

## 2026-12-21 — Caravel-sized chip: 2KB SRAM timing, KWS accuracy, first full-size layout

Stages 1b–4 (loadable SRAM memories, the Caravel user design, full-chip simulation, keyword spotting) are written up in `docs/caravel_soc.md` and `bench/kws/README.md`. This entry records the results that closed on 12-21, and the first layout on the real user area.

**2KB SRAM macro characterized** (OpenRAM SPICE, `asic/sram2k/char/`, the 1KB method). Liberties: `asic/sram2k/macro/*_{TT_1p8V_25C,SS_1p6V_100C,FF_1p95V_n40C}.spice.lib`, plus `.spice.flow.lib` copies with OpenRAM's table-edge pin limits relaxed (`relax_lib_limits.py`).

| Corner | Minimum period | Clock to `dout` | 1KB macro |
|---|---|---|---|
| TT | 5.752ns (≈174MHz) | 1.95–2.69ns | 5.605ns |
| SS | 15.0ns (≈66.7MHz) | 3.26–5.10ns | 14.375ns |
| FF | 3.54ns | 1.30–1.65ns | 3.491ns |

The chip's SRAM-limited ceiling is now ≈174MHz typical / ≈66.7MHz guaranteed (1KB macro: ≈178 / ≈69.6). The vendor TT liberty shipped with the macro claims 1.956ns and 0.38ns clock-to-out, both far from what the SPICE netlist does.

**Keyword spotting accuracy** (MLPerf's own pipeline, `bench/kws/accuracy.py`): **90.10%** on MLPerf's 1,000-clip benchmark set (labels identical to `y_labels.csv`), **91.62%** on the whole test split. `kws.c` matches TFLite on all 4,890 real clips, so these are the C code's accuracies too.

**Verification on 12KB + 16KB**: `tb_soc` at two clock ratios; Sail co-simulation of CoreMark; 450 random programs (300 rv32im, 150 rv32i): all match. Almost every arch test is 22–39KB and cannot fit; they keep their coverage on the larger configuration, whose RTL differs only in the bank count.

**First full-size layout, `runs/cv1`** (2,920 × 3,520µm, 14 macros, 6ns implementation clock). It was killed by a WSL restart during Magic DRC; everything through post-route STA had finished. `asic/core_pipelined/period_sweep.sh` (now taking `SRAM=`/`TOP=`/`FINAL_DIR=`) with the real per-corner liberties:
- TT −15.8ns, SS −58ns, FF −5.7ns at 5.75ns. Slack improves only 0.5ns per 1ns of period: the paths start at the SRAM's falling edge.
- Worst path: an instruction bank's `dout0[8]` → its raw register's enable mux. The net is 0.53pF and unbuffered (the register sits far from the macro, and 17 antenna diodes were added on that wire). With the real liberty, the macro's output takes 13.3ns with a 19ns slew.
- Cause: cv1 implemented against the **vendor TT liberty**, whose strong output model meant repair never buffered `dout`. This is the 1KB macro's `lfw_6ns` lesson again (design-notes 2026-11-19); the fix then was the SS SPICE liberty in the flow.
- Clock insertion delay ≈2.7–3.3ns across the die. Hold fails only on input ports (`ld_*` loader pins of the `asic_core_sram_top` stand-in, external delay 1.2ns). In the tapeout, the `user_project_wrapper` drives those pins from the Wishbone side through the synchronized handshake, so they are not chip I/O timing.

**`runs/cv2`**: same configuration, flow liberty = the 2KB **SS SPICE** `.flow.lib`. The SRAM outputs are buffered now; TT at 5.75ns goes from −15.8 to −4.87ns overall. What remains internally is the fetch loop: bank select → bank multiplexer → next PC → SRAM address/`csb`, in one cycle.

**Floorplan, density and fetch-loop RTL** (setup slack of the worst register/macro → register/macro path, per-corner SPICE liberties; the "all paths" column includes the loader pins of the stand-in top):

| Layout | Change | TT at 5.75ns | SS at 15.0ns | SS at 15.0ns, all paths |
|---|---|---|---|---|
| `cv2` | 50% density, instruction banks in the left column | −3.90 | −1.07 | −3.56 |
| `d70` | 70% density | −2.85 | −1.35 | −2.38 |
| `d85` | 85% density | −2.27 | −0.58 | −2.05 |
| `fl1` | flank floorplan: 7 macros down each side, instruction banks in the middle rows, core between them; 50% | −1.77 | +0.64 | −1.62 |
| `fl2` | `fl1` + the RTL change below | **−0.915** | **+1.448** | **+1.448** |

- The flank floorplan is now `macro_placement.cfg`. `config.json` had `PL_TARGET_DENSITY`, a name this OpenLane ignores (it used its default, 50%); it is now `PL_TARGET_DENSITY_PCT`.
- **RTL (cycle-identical):** the SRAM build predecoded jumps/branches/returns *behind* the bank multiplexer (the ROM build does it before its registers; the SRAM data arrives too late for that), and one select flop per bank fed the whole word through a three-level buffer tree. Now each output byte, the hazard compare and the predecode have their own select registers (`keep_reg`), and predecode runs on every bank's raw word, with the bank selected after it.
- **`fl2`:** setup met at SS 15.0ns on every path, so the SRAM's own minimum period is the slow-corner limit: **≈66.7MHz guaranteed** for setup. TT internal paths need ≈6.67ns: **≈150MHz typical** (SRAM limit ≈174). Register-to-register hold is clean at all corners. Not signed off: input-pin hold on the stand-in top fails at TT/SS (−0.43/−1.47ns), loader outputs miss at TT, and DRC/LVS have not been run (experiments stop at post-route STA).
- **Follow-ups, `fl3` and `fl4`:**

| Layout | Change | TT at 5.75ns, internal | TT, all paths | SS at 15.0ns, all paths | Hold |
|---|---|---|---|---|---|
| `fl2` | (above) | −0.915 | −2.111 | +1.448 | input pins fail at TT/SS |
| `fl3` | 85% density | −1.447 | −1.814 | +0.490 | input pins fail at TT/SS/FF |
| `fl4` | 50%; loader pins registered; `ret` matched per byte | −1.075 | **−1.075** | **+2.032** | **met at all corners** |

  - `fl3`: hold repair for the stand-in top's loader pins put a 0.6ns delay cell on the fetch address, which the loader shares. In the chip `riscv_soc` registers those signals, so `asic_core_sram_top` now does too, and `core_sram.sdc` exempts the `ld_*` input pins from hold.
  - The `ret` predecode was ≈2.1ns of `or4_1` chain. A predictable `ret` is one fixed word (0x00008067), now matched by four parallel byte compares (`keep_match`), with a simulation check against `predecode()`. Same verification as above, rerun: all match, 467,329 cycles.
  - `fl4` needs ≈6.83ns at TT: **≈147MHz typical** over all paths (`fl2`: ≈150 internal, but ≈127 with its loader pins). **≈66.7MHz guaranteed**, SRAM-limited, with 2ns to spare. The TT limit is now shared by two paths: the load/store address adder → data bank decode → `csb`, and the fetch address.
- **Verification of the RTL change:** 450 random programs match Sail on 12KB + 16KB; 20 rv32im programs each on the non-SRAM ASIC and FPGA configurations match; `tb_soc` passes at both clock ratios with an unchanged 467,329 cycles.
- **Operational:** the first `d70`/`d85`/`fl1` runs were cut off when WSL ran out of memory (15GB): `cv2`'s Magic DRC (6.3GB) beside three detailed routes. Full-chip DRC must run alone.

**Signoff of `runs/fl4`** (commit 7acb845):

| Check | Result |
|---|---|
| LVS | clean |
| KLayout DRC, route DRC, illegal overlap | 0 |
| Magic DRC on the GDS, SRAM macros as LEF abstracts | **0** |
| Antenna | 0 nets, 0 pins |
| Power grid | 0 violations, worst drop ≈5mV (TT) |
| Slew/cap/fanout against library limits, standard cells | TT and FF 0; **SS 13 slew + 2 cap entries on 2 nets** |

- **Magic DRC** (`asic/core_sram/magic_drc_bb.sh`): OpenLane's step loads the full transistor layout of all 14 macros (6.3GB, the out-of-memory above). Reading the macro's LEF first with `gds noduplicates true` keeps it abstract: ≈13 minutes, ≈2.3GB. The zero was checked: the same full-chip run with one met1 sliver planted in the top cell (`PLANT=1`) reports it. (A cell just painted with only the sliver gives an empty `drc listall why`; the self-test goes through a GDS file.)
- **Clock root net:** `clk_i`'s pin is at the bottom edge and the first clock buffer in the middle of the die, with no buffer between: slew 2.35ns at SS (limit 1.5). To fix in the Caravel wrapper, where the pin position is fixed: a buffer near the pin.
- **`_23984_`:** an `and3_1` with an output slew 4% over at SS.
- **SRAM liberty range:** the SPICE tables cover input edges of 1.25–40ps and loads up to 27.6fF. In the layout, macro pins see up to ≈1.9ns slew at SS (591 entries over the liberty's 0.5ns pin limit), so STA extrapolates the macro's delays and setup times far outside the characterized range. Re-characterize at realistic edges and loads before a tapeout.

## 2026-12-21 — Caravel `user_project_wrapper`: first layouts

`asic/caravel_wrapper/`: `user_project_wrapper` (riscv_soc + 14 SRAM macros) laid out flat, on Caravel's fixed pin template (`user_project_wrapper_template.def`) and power ring. Same macro placement as `fl4`.

- **Constraints** (`user_project_wrapper.sdc`): `user_clock2` (core, 6ns for layout) and `wb_clk_i` (25ns) asynchronous; the Wishbone I/O delays are Caravel's own (`base_user_project_wrapper.sdc`). `pnr.sdc` is generated from it with 0.6ns more hold margin on the Wishbone inputs (hold repair doesn't see SS). `corner_sta.sh` re-times a run per corner with the SRAM's SPICE liberties and checks library slew/cap limits.
- **Power grid:** eight supply nets. Caravel's template strap pitch (180µm) left standard-cell rows between SRAM rows with no power strap (PDN-0179). The ring and strap widths are fixed by Caravel; the pitch is ours: 162.18µm = a third of the macro row pitch, offset so every gap gets vccd1 and vssd1.
- **Clock root:** `CTS_CLK_MAX_WIRE_LENGTH` 600 (default 4419µm, longer than the die) puts buffers between the `user_clock2` pin and the tree: the 2.35ns root slew of `fl4` is gone.

| Layout | Post-route repair slew/cap margin | Core SS at 15.0ns | Core TT at 5.752ns | Wishbone hold (SS) | Cell pins over library limits (SS) |
|---|---|---|---|---|---|
| `w1` | 40/30% | +0.741 | −1.801 | **−0.394** (`wbs_we_i`) | 11 |
| `w3` | 50/40%, hold margin | **−1.500** | −2.991 | +0.795 | 2 |
| `w4` | 40/30%, hold margin | **+0.712** | −1.775 | +0.860 | 6 (worst 4% over) |
| `w5` | 20/20%, hold margin | +0.537 | −1.811 | +0.832 | 14 |

- **`w4` is the candidate:** setup met at SS 15.0ns and hold met at all corners: **≈66.7MHz guaranteed** (SRAM limit), **≈133MHz typical** (needs ≈7.53ns; the path is instruction register → register-file read).
- **Tighter slew margins backfire:** at 50% the repair chained 17 `clkbuf_1` within 80µm on one register-file net (≈2.9ns at SS).

**Signoff of `runs/w4`** (commit 8c6ac3b): LVS clean, KLayout DRC 0, route DRC 0, illegal overlap 0, antenna 0, power-grid violations 0 (worst drop ≈6mV, TT), critical disconnected pins 0, Magic DRC on the GDS 0 (SRAM macros as LEF abstracts). `w3`, same floorplan, gave the same. Left: 6 pins up to 4% over the library slew limit at SS, and the SRAM timing extrapolation described for `fl4`.

**Full-chip Caravel simulation** rerun on this RTL (`run_caravel_test.sh soc_smoke`): the management core loads and runs the program, all result words correct (PASS=1 FAIL=0).

## 2026-12-21 — ChipFoundry no longer accepts OpenRAM SRAM macros

Found on reading ChipFoundry's submission checker (`cf-precheck` 053b6d2, github.com/chipfoundry/cf-precheck) before running it:

- **`openram_sram_check`** (added 2026-12-01, commit d40441d; not optional) fails any sky130 design whose GDS has a cell named `sky130_sram_*` or containing `openram`: "OpenRAM SRAM macros are no longer accepted for tapeout." All 14 macros of `runs/w4` are such cells, so **the current layout can't be submitted.** Not run: the rule is read from the source.
- **Replacement offered:** ChipFoundry's commercial single-port SRAMs, `CF_SRAM_{1024,4096,8192,16384}x32` (4/16/32/64KB). Views (GDS, LEF, liberty, Verilog) are public on their GitHub; using them in a tapeout costs a flat **$2,500 per project**, any sizes and count (chipfoundry.io/ip-catalog, category 6), on top of the $14,950.

| | OpenRAM 2KB (now) | CF_SRAM 4KB |
|---|---|---|
| Area | 0.285mm² (0.142mm²/KB) | 0.119mm² (0.030mm²/KB) |
| Minimum period in the liberty | 5.752 TT / 15.0 SS ns (ours, SPICE) | 8.0ns at every corner read (TT/SS/FF) |
| Read data | after the falling edge | rising edge to DO, up to 5.2ns at SS |
| Liberty range | up to 40ps slew, 27.6fF | up to 1.5ns slew, 0.5pF |
| Metal used (LEF) | met1–4 | met1–3 |
| Write mask | per byte | per bit |

- So the memory-size decision of 2026-12-21 (12KB + 16KB because macros block routing) and the off-chip-only status of keyword spotting rest on a macro that is no longer usable. **Decision pending with the user.**

## 2026-12-22 — Chip memories switched to ChipFoundry's CF_SRAM: 16KB + 64KB

Decided with the user: 4 + 16 `CF_SRAM_1024x32` (4KB), so that keyword spotting fits on the chip; $2,500 flat fee at tapeout. The 32KB and 16KB macros were passed over: one timing library each, against twelve for the 4KB one.

**RTL.** The macro drives its data from the rising edge, so `sram_banks` selects the bank and predecodes *before* the output register. The per-bank 32-bit registers (14 of them), the per-bank predecoders and the per-byte select copies of 2026-12-21 are gone. Cycle behaviour is unchanged (CoreMark 467,329 cycles through Wishbone).

**Floorplan and power.** Two bands of 10 macros, pins towards the core between them. The core's met4 straps run over the macros and drop onto all 69 met2 supply strips of each; the strap pitch is a third of the macro column pitch, so every channel has vccd1 and vssd1.

**Layouts** (6ns layout clock; `corner_sta.sh`, ChipFoundry's liberty per corner; the SRAM's own minimum is 8.0ns):

| Layout | Change | SS needs | TT needs | Pins over library slew at SS |
|---|---|---|---|---|
| `c1` | first | 14.67ns | 7.34ns | 37 (24% over) |
| `c2` | `ret` match balanced | 13.42ns | 7.58ns | 30 |
| `c3` | + hold margin 0.1 → 0.02ns | **13.19ns (75.8MHz)** | 7.45ns | 7 (7% over) |

- `c1`'s worst path was `ret` detection mapped as a chain of or4 cells, the 2026-12-21 finding again.
- **Correction: `c2` to `c6` miss hold at FF** (`c3` by 0.070ns, `c6` by 0.175ns, mostly SRAM byte masks); an earlier version of this entry and commit 09af720 said `c3` met it. Only `c1` does. Fix below.
- With the default 0.1ns hold margin, hold repair put 750 delay cells in, some on shared critical wires (2.7ns at SS on the store byte mask) for violations of under 0.1ns. At 0.02ns: 332.

**The macro's LEF has two traps:**
- *Its metal-2 obstruction covers its own supply pins,* so Magic reports every power via (7,937 DRC, 129,881 "illegal overlaps") and could not tell a good contact from a short. `check_macro_contacts.py` checks the real GDS instead: `c1`'s 6,300 supply contacts are all on the right strip and none of our metal bridges two supplies (a planted bridge and swapped supplies are found).
- *It has no antenna data,* so the antenna checker skipped every SRAM input. With the smallest standard-cell gate area assumed (0.126um2; the integration guide says inputs load like a minimum gate), `c3` has 12 violating nets that the flow had reported as 0. `make_flow_lef.py` adds that data from now on. **Ask ChipFoundry for the real gate areas before a tapeout.**

**ChipFoundry's precheck** runs from their container (`run_precheck.sh`). On `c1`: top cell, GPIO defines, XOR against the golden wrapper, off-grid, pin labels, spikes, cell names and OpenRAM pass.

**From `c3` to a clean layout** (each found by a check, fixed at its cause):

| Layout | Failed on | Cause and fix |
|---|---|---|
| `c4` | 10 antenna nets | `vpwrac`/`vpwrpc` have a port on each side; diodes went to one, the wire to the other, 400um away. `flow.lef` keeps one port. |
| `c6` | LVS (230 errors, 40 nets) | With the right port kept, the router's wire only abuts the pin's edge. ChipFoundry's LVS accepts that; Magic's extraction from DEF calls it open. The left port is used (overlapped, LVS clean in `c4`). |
| `c6` | hold, 0.175ns at FF | The SRAM needs 0.6ns hold and repair works from estimated wires. `pnr.sdc` asks for 0.2ns more at the SRAMs' clocks; margin 0.06ns elsewhere. |
| `c7` | slew, one clock branch, 0.04ns over 1.5ns at SS | A clkbuf_8 feeding three SRAMs. New step `RiscvCpu.SRAMClockCTS` makes it a clkbuf_16. |
| `c8` | 297 pins over slew at SS | Stricter slew repair (52%) made it worse; stays at 45%. |

**Magic DRC with the SRAM's real GDS** (`REAL=1`): 3,124 reports, all inside the 20 SRAMs, all at places where the vendor's macro alone gives the same report. In mirrored macros 1,122 of them (diff/tap.1) are offset by one 0.15um band: Magic marks the other side of the edge. None of our own shapes are on the diffusion or well layers there. **Ask ChipFoundry to confirm these are waived.**

**Gate-level simulation of the routed netlist** (`bench/gls/run_soc_gls.sh`): CoreMark over Wishbone from three random power-up states, 467,329 cycles like the RTL. Of seven netlists with one xor turned into an or, five fail; the other two are probably not exercised by CoreMark.

**Result: `runs/c9` passes every check** (`c10`, with clock wires limited to 450um, was faster at SS but missed hold by 14ps):

| Check | `c9` |
|---|---|
| Setup, core clock | SS +1.008 at 15.0ns → 13.99ns, **71.5MHz guaranteed**; TT +0.704 at 8.0ns → **125MHz typical**, the SRAM's 8.0ns minimum |
| Hold (0.25ns uncertainty included) | met at all three corners; FF +0.018 core, +0.104 Wishbone |
| Wishbone setup, 25ns | SS +7.28ns |
| Slew / load, library limits | 0 pins at all three corners |
| LVS, KLayout DRC, route DRC, antenna, power grid | 0 (antenna with the assumed SRAM gate areas) |
| Magic DRC | 3,124 reports, all matching the vendor's macro alone |
| ChipFoundry's precheck | 14/14 |
| Gate-level CoreMark | passes from 3 power-up states |
| Full-chip Caravel simulation (`soc_smoke`, RTL) | passes |

The hold repair cost speed: `c4` reached 12.9ns at SS but failed hold. Faster needs less skew between the SRAMs' clocks and the registers that drive them.

OpenLane still exits with an error on this run: it counts setup at the 6ns layout clock (tighter than the target on purpose) and Magic's false overlaps from the LEF obstruction. The checks above replace those two.

**Open before a tapeout:** ChipFoundry's real SRAM gate areas; their confirmation of the macro's Magic DRC reports; gate-level simulation covers function only (no delays).

`asic/core_sram/config.json` (the old core-only OpenRAM layout) no longer matches the RTL and is kept for reference only.

## 2026-12-28 — ML accelerator and faster core adopted on master

Decided with the user: the accelerator branch becomes the main line. The PC's unpushed work (layout `c13`,
INT8 dot-product instructions in the core) will be rebased onto it later.

**What it is.** A memory-mapped INT8 accelerator for the keyword-spotting network, on the data memory's port, not
custom instructions: the core writes a list of descriptors, starts it with a store, and sleeps (`WFI`) until it is done. 64
multipliers in an 8x8 array, a 64-bit memory connection, requantizers. This replaces steps 1 to 3 of the
original plan (`CUSTOM.MAC`, SIMD, 4x4 systolic array) for this network. Why, and every figure: `docs/nn_accel.md`.

**Decisions on the way:**
- *Gains must be relative.* The first 64-multiplier version took three times the area for three times the speed. The
  one kept does the same work with 26% less accelerator area and 48KB of data memory instead of 64KB (keyword spotting
  uses 44KB): 3.05 times the speed of the 16-multiplier layout `j3` per area, 38% less energy.
- *Timing is judged at -40C too, with 5% on-chip variation.* The cold slow corner is the slowest in sky130. `c9` was
  never checked there.
- *One full layout, after all changes were in.* The last nanosecond came from edits on the routed layout.
- *Lower supply voltage* would save more energy, but needs ChipFoundry's confirmation.

**Flow changes** that other layouts should use are in `docs/handoff_layout_flow.md`. The most important: OpenLane's
timing step leaves out wires (item 19), and its Yosys misreads `~W'(x)` (item 16).

**Open before a tapeout:** as on 2026-12-22 (SRAM gate areas, Magic reports inside the SRAM), and whether
ChipFoundry's harness can supply less than 1.62V. Nothing has been submitted.

## 2026-12-28 (later) — FPGA build, whole-chip test, and better use of the multipliers

Asked for by the user: the accelerator design compiling for the Arty A7-35T and meeting timing (no board test), keyword
spotting simulated on the whole Caravel chip, and more work out of the 64 multipliers. No new full layout yet.

- **Measure first.** The multipliers were idle half the time, and mostly for small reasons: results, parameters and
  inputs shared one memory port with the weights, two requantizers could not keep up with the depthwise layers, and
  the core prepared the input before the accelerator started. Each was fixed and measured on its own (`docs/nn_accel.md`).
- **Rejected:** more depthwise multipliers' worth of hardware; those layers now take a fifth of the time.
- **FPGA:** the ASIC's leaf cells (adder trees, latches, SRAMs) are swapped for DSP blocks, carry chains and block
  RAM under `NN_FPGA`; everything above them is the same source. DSP blocks are 93% used, so anything with more
  multipliers needs two INT8 multiplications per DSP block, or a larger board (`fpga/README.md`).
- **Caravel's simulation now also runs without Docker** (`NATIVE=1`, `docs/caravel_soc.md`).
- `vivado_synth.tcl` had been broken since the accelerator was merged (quotes, missing files). Repaired, not run: no Vivado here.

## 2026-12-29 — Why the multipliers are not always busy, and idle power

The user asked why the accelerator does not use its hardware 100% of the time. Answer: the array fits the pointwise layers
(78% of the multiplications); depthwise layers need 9 multiplications per result, not 64, so there reading inputs and
finishing results are the limit. Full use is not the goal, speed per area and energy are. Two losses were still worth removing:

- **Rows change pixel in turn instead of together**, so the weights never pause. First thought to need a second 512-byte buffer
  (about 3% of logic and SRAM area); reading the new inputs over the old ones during their last use needs none.
- **Depthwise slides down the map** and keeps the output rows in progress, instead of computing separate blocks of 4 x 2.
- Together 1.15x faster for 0.3% more logic and 4% less energy per inference (before layout). `docs/nn_accel.md`.
- **Rejected:** starting the core's input preparation later (0.1% faster, a third of the safety margin).

**Idle power was the bigger finding.** With the core stopped, the user area still draws 31mW at 100MHz, because nothing
stops the clock. Listening at 50 inferences per second at 125MHz, about 90% of the energy would go into waiting. Open, for the user to decide:
a clock gate at the root of the core's clock, or a slow clock from Caravel (to be checked). The user chose the clock gate; it is in
`riscv_soc.sv`. Its test also found that STATUS could show the previous run's `done` just after a restart; fixed.

**Two scripts were wrong or slow:** `asic/power/sim.sh` kept using an old simulator after a new synthesis (now rebuilt;
the figures published before were checked against their cycle counts and are of the right netlists).

## 2026-12-29 (later) — Review of every block, before the final layout

The user asked whether any block is bloated or limits the clock, then to fix what is worth fixing before the final layout.
Area of each block was measured with synthesis kept inside its borders, and each change on its own, then all together.

- **One adder tree instead of finished partial products** (`nn_heap` with a register inside, `rtl/nn_cells.sv`). The core's
  multiplier was sixteen 8x8 tiles, each reduced to two words before the next layer: 28% smaller now, first stage as
  fast. The four requantizers each finished four 24x8 products with an adder: 11% smaller, slowest path 9.5 -> 7.0ns.
  The register sits where the columns are nine (multiplier) or four (requantizer) bits high; other heights were measured.
- **Fetch:** the branch predictor's late hit now only drives the last multiplexer in front of the program memory's address.
  Jump and branch target adders have the program counter's 14 bits, not 32.
- **The branch comparison is the ALU's own subtraction** (it had an adder of its own); `pc + immediate` got a fast adder.
- **Divider:** one adder instead of three. A divide takes 37 cycles, was 36.
- **Registers stand still while the core sleeps or divides:** EX, MEM and WB hold bubbles then, so their data registers
  need no clock. Preferred to one gate for the whole core: that needs the wake-up signal early in the clock tree.
- **The halt detector uses the accelerator's copy of the last store** instead of a second one.
- **The clock now also stops once the program has stored its halt word**, not only when the firmware clears `run`.

Together 4.3% less logic and 5% less energy per inference before layout, with the same cycles. The slowest paths left are the
accelerator's, all within 0.2ns of each other: a faster clock would need another pipeline stage in several places.

**Not done:** clock gates for the accelerator's sequencer counters (about 0.4% of logic; their enables settle late); fewer copies of the operand
buffer's outputs (they feed 64 multipliers every cycle).

**Yosys** takes minutes over one large generate loop: `nn_heap` has a module per layer for that reason only.

**Accesses across a word boundary are now reported** (asked for by the user, after the question whether the five failing arch-tests
are worth fixing). They are not: only the optional `Zicclsm` tests need it, compilers do not produce such accesses, and it would cost
a second memory access and a stall on the core's memory path. But the core went on silently with a wrong result, where RISC-V
expects an exception. Now it sets STATUS bit 3 until the next run (two flip-flops and a compare in the core, one and a synchronizer in the
bus side), and simulation stops with an error unless `+ALLOW_CROSSING` is given (the tests that do it on purpose).

**First layout of the reviewed design: branch prediction a cycle ahead, and no outer SRAM row.** At -40C and 1.60V the slowest path was
the predictor's lookup in the fetch cycle: tag compare, next PC, then up to 2mm to the instruction SRAMs. It now happens one
cycle earlier, with the address that follows unless fetch jumps, and its answer is a register. The price is that the first
instruction after a predicted jump is not predicted at fetch: CoreMark 407,603 -> 409,105 cycles (2.45 -> 2.44/MHz), random programs +0.7%.
The other half of the problem was the floorplan (docs/handoff_layout_flow.md, item 17).

## 2026-12-30 — The final layout

`r11` replaces `y3`. Figures and checks: docs/nn_accel.md, "Final layout"; how it was made: docs/handoff_layout_flow.md, items 24 to 28.

- **What it brought:** 1.55x fewer cycles, 13% less energy per inference, idle power from 31.0 to 0.55mW. The clock is only 1% faster
  than `y3`'s, and the logic is 6% larger, not smaller as estimated before layout. Speed per area is 1.52x.
- **What limits the clock now:** the adders of the accelerator's multipliers, and the address path to the data memory, both real logic. A faster
  slow corner needs another pipeline stage, not more layout work.
- **Accepted as final** at 13.89ns: the best round of edits had 13.84ns, with slow edges left, so more rounds promised under 1%.

## 2026-12-30 — After the final layout: comparison, glitches, partial sums

**Energy per inference is 99.2µJ, not 83.5µJ.** The earlier figures left out glitches. `asic/power/glitch_sim.cpp` adds them (docs/nn_accel.md).
Older figures were not redone; compare them only with 83.5µJ.

**NVDLA `nv_small`, built with our own flow, has 4.7 times our accelerator's logic and takes about twice as long for keyword spotting**
(docs/comparison.md, with what is estimated). It is the more general design.

**Partial sums, asked for by the user.** Anomaly detection showed that the accelerator could not take rows of more than 64 inputs. Considered:
- *Keep the sums in the row's unused accumulators* (7 of 8 lanes idle in a matmul): no memory traffic for sums, but the operand buffer would have to be
  reloaded every 8 channels: half the time or a second buffer.
- *Save them in data memory* (chosen): 6 beats per channel on port B, which has the room, and no new storage but the start values.
- A gap between input rows came a day later (docs/nn_accel.md): image classification needed it, anomaly detection does not.

They are in the RTL only. A chip with them needs a new layout, the user's decision. For networks beyond keyword spotting the limit is now
loading weights: 48KB of data memory, and a core that must stop while the host writes.

## 2026-12-30 — Networks whose weights don't fit: measured, and what would help

Asked for by the user: would loading weights while computing pay off? **No. Caravel can't deliver weights fast enough for it to matter.** This replaces
a first estimate on paper, which had assumed 5MB/s from the flash and 80% of the multipliers in use; both were wrong.

**Loading, measured in the simulation of the whole Caravel chip** (`bench/caravel/run_caravel_test.sh load`, 40MHz):

| Caravel's core copies from its flash to our memory | |
|---|---|
| Firmware as today | 149 clocks a word, **1.07MB/s** |
| Flash clock at its fastest (20MHz, one register write) | 85 clocks, **1.88MB/s** |
| No flash read at all, only writes | 15 clocks, 10.7MB/s |
| (our bus interface with an ideal master) | 7 clocks, 23MB/s |

Caravel's flash controller has one data line in hardware, so 2.5MB/s is its ceiling. A faster bus interface of ours would change nothing.

**Computing, from measured layer shapes** (`bench/nets/`, every output checked), at 125MHz (typical, 1.80V, 25C):

| Time per input, ms | Load (best firmware) | Compute | Gain from overlapping them |
|---|---|---|---|
| Image classification (80KB) | 42.6 | 5.54 | 1.13x |
| Visual wake words (230KB) | 122 | 2.19 | 1.02x |
| Anomaly detection (8 inputs per load) | 19.4 | 0.04 | 1.00x |

- **Image classification uses 28% of the multipliers.** Its 3x3 layers have few channels, so the partial sums cost more memory accesses than the weights. A
  pitch between input pixels (3 kernel columns in one operation) takes it to **2.94ms, 53%**. Tried on a copy of the RTL: 4 lines, +0.05% area, the same
  slowest path (10.66ns, was 10.61ns), 3 seeds of 200 random tests pass, a planted fault is caught. Added to the design on 2026-12-31 (docs/nn_accel.md).
- **What the totals assume:** the core picks every other pixel at 3 cycles a word (not measured); the network's additions run as a 2-tap depthwise
  operation, which differs from TensorFlow Lite by 1 in up to 1.2% of the outputs. Exact additions on the core would cost several times more.
- **Memory:** image classification needs up to 48KB for data beside its 80KB of weights, visual wake words 54KB beside 230KB. Neither runs as it is.

**Ways to get the weights in:**

| | Image classification | Visual wake words | Cost |
|---|---|---|---|
| Caravel's flash, best firmware | 48ms | 125ms | none |
| Own flash reader, 4 data lines at 33MHz (16.5MB/s) | 10.4ms; 7.8ms with the pitch | 16.1ms | small logic, 6 pins; not designed |
| That, and loading while computing | 5.5ms; 4.9ms | 13.9ms | also control and memory for two sets |
| Everything on the chip | 5.5ms; 2.9ms | too big: about 8.5mm2 of SRAM, of 10.3mm2 | image classification: 80KB more, +2.4mm2 |

33MHz is the output limit Tiny Tapeout publishes for the same pad cell (sky130_ef_io__gpiov2_pad).

**Energy says the same.** Reading image classification's weights from the flash takes about 0.6 to 3.5mJ at Caravel's speed (4 to 25mA at 3.3V: range of
published figures for Winbond's 128Mbit parts, the datasheet's table was not reachable), against 0.5 to 0.7mJ for computing. Weights have to be on the chip for good energy;

**Conclusion:** the chip is a keyword-spotting chip, where the weights fit and none of this applies. Don't build overlapped loading or a faster bus interface. The pitch is
worth having in any next layout. An own flash reader or more SRAM only if a larger network becomes a goal, which is the user's decision.

## 2026-12-31 — Needing less memory for larger networks

Asked for by the user, after the comparison with NVDLA showed that memory, not the accelerator, decides the relative result for larger networks
(SRAM is 1.90 of our 3.09mm²; a 4KB block takes 0.119mm²). Measured on the real network files; nothing of it is in the chip or its software yet.

| Data memory needed, KB | Before | Exact, 8-bit weights | With 5-bit weights | With 4-bit weights |
|---|---|---|---|---|
| Visual wake words | 285 | **57 to 68** | not tested | not tested |
| Image classification | 128 | 95 to 107 | 66 to 78 | 57 to 69 |
| Anomaly detection | 280 | no gain found | not tested | not tested |

Includes 2.5KB for partial sums and operations. The range: rows one at a time, or in strips of 4, which the accelerator needs for full speed.

1. **Remove what the network doesn't use (exact).** 83% of visual wake words' weights are 0, most in whole channels. Dropping channels nobody reads and
   folding constant ones into the last bias leaves 33KB of 208KB of weights and 3.9M of 7.5M multiplications. All outputs equal on 24 and 40 inputs
   (`bench/nets/prune.py`), and equal by construction. The other networks have no such channels (1% to 9% zeros). It would help any chip, NVDLA too.
2. **Run row by row (exact).** A row of a feature map is dropped once no later row needs it (`bench/nets/rows.py`): 12 to 24KB instead of 48 or more, additions
   included. Software only. The input arrives in strips; the host can write between runs of the core, as anomaly detection does.
   Visual wake words, reduced and with its first layers in strips: about 237,000 cycles, 1.9ms at 125MHz (typical, 1.80V, 25C), from measured layers.
3. **Fewer bits per weight (not exact).** Without retraining, on 1,000 real inputs each; image classification's are recompressed JPEG copies, so only the differences count:

| Accuracy | 8 bits | 5 bits, table of 32 values per layer | 4 bits, table of 16 | 4 bits, linear |
|---|---|---|---|---|
| Image classification | 75.2% | 73.3% | 67.9% | 59.5% |
| Keyword spotting | 90.2% | 90.1% | 88.4% | 88.3% |

   The decoder for the weights would add 0.030mm² (5 bits) or 0.015mm² (4 bits) of logic, synthesized alone. 4 bits need retraining, not tried.
4. **Lossless compression (Huffman)** saves 5 to 8% on image classification and keyword spotting, 35% on anomaly detection. Not worth a decoder.

**The program memory is nearly empty:** keyword spotting's program takes 1.9KB of 16KB. Two ways to use that:
- *Smaller chip:* 4KB of program memory saves 3 blocks, 0.36mm², 12% of the cells' area, at the same keyword-spotting speed.
- *Larger networks:* 4KB program and 64KB data is one block more than today (+0.12mm², +4%). Visual wake words then fits with its weights on the chip,
  exactly, instead of waiting 122ms for them; image classification only with 4-bit weights.
- Either way CoreMark and other larger programs no longer fit. Needs a new layout.

## 2026-12-31 — 4KB of program and 64KB of data: visual wake words on the whole design

Built and simulated on the user's go-ahead, no layout. With the define `DATA_64K` the user design has 1 + 16 SRAM blocks instead of 4 + 12; without it, it is
as before. The only change to the logic is parameters (`IMEM_BANKS`, `DMEM_BANKS` of `riscv_soc`), and the accelerator's rule for when its two ports collide.

| | 16KB + 48KB | 4KB + 64KB |
|---|---|---|
| Visual wake words | weights don't fit | **254,753 cycles, 2.04ms** at 125MHz (typical, 1.80V, 25C) |
| Keyword spotting (4 inputs over the bus) | 225,179 cycles | 225,179 cycles |
| SRAM blocks | 16 | 17, +0.119mm² |
| Logic, synthesized | 0.9017mm² | 0.9020mm² |
| Slowest path before layout, 1.60V, 100C | 10.76ns | 10.76ns, the same path |

- **Checked:** 60 photos (CIFAR-10, enlarged) and more generated images: every output equals TensorFlow Lite's. Also with the slow-path check. Four planted
  faults are caught: two paddings left out, two in the port rule. Accuracy on the real test set: 2027-01-01. Energy: next entry.
- **24% of the multipliers are at work** (3.89M multiplications). After removing channels the layers are narrow, and strips read some rows twice. The strips
  take 200,000 of the cycles; copying the rows that two passes share about 16,000 of them; collisions between the two ports 4% of a pass.
- **The image is now the limit on Caravel:** 27,648 bytes per image take 15 to 26ms at the 1.07 to 1.88MB/s measured there, 1.2ms on an ideal 40MHz bus. The
  weights (45KB with everything else) are loaded once; before, they had to come for every image, 122ms.
- **A mistake the photos found:** the program cleared 8 bytes too many next to the first image row. The first two generated images hid it. All 687
  operations compared one by one with the Python model showed that the hardware was right. A compile-time check now guards it.
- `bench/vww/README.md` has the memory map. CoreMark no longer fits in 4KB.

## 2026-12-31 — Energy with 4KB + 64KB of memory

Synthesized gates with an estimated clock tree, 1.80V, 25C, no glitches (`asic/power/sim.sh accel64` and `vww64`, then `power.sh`). Compare only with other figures
before layout: `r11`'s final 99.2µJ for keyword spotting was 53.0µJ at this stage.

| | Keyword spotting | Visual wake words |
|---|---|---|
| Energy per inference | **53.0µJ**, the same as with 16KB + 48KB | **173µJ** (172.4 and 174.3 for two photos) |
| Per multiplication | 20pJ | 45pJ |
| Multipliers at work | 76% | 24% |
| SRAM | 42% | 43% |
| Clock and registers | 31% | 36% |
| Other logic | 27% | 21% |
| Power at 125MHz | 122mW | 85mW |

- **The extra SRAM block costs no energy that shows:** an unused block takes 0.35pJ per cycle.
- **A multiplication costs 2.2 times as much in visual wake words.** Narrow layers fetch more bytes per multiplication, and the clock runs through the pauses.
  So fewer pauses (plan, 1.2) can save part of the 36% for clock and registers, but not the memory accesses: those need fewer repeated reads.
- Accesses are counted exactly; the logic comes from 3% of the cycles, in 40 and 67 windows. Sampled and counted SRAM energy differ by 2% and 5%.
- Not included: writing the image into memory, 1.0µJ for the SRAM plus the bus. The outputs were right on the gates too.
- Expected after layout: about 325µJ, if it grows as keyword spotting did.

## 2026-12-31 — Narrow layers: change the order, not the size

The user asked for fewer pauses and fewer repeated memory reads in narrow layers. Counting why the multipliers waited showed that more hardware was not the answer: 8 pixels in
the buffer and weights streaming is the wrong way round when rows are short. Keeping the weights and streaming the pixels, plus turned strips and a better image
layout, gives visual wake words 1.56x the speed per area and 21% less energy for 0.5% more logic. Details, figures and the fault found: docs/nn_accel.md.

- **Rejected: a second copy of the whole output buffer.** It would remove the same waits for about 1% more logic, but none of the repeated reads.
- **Rejected: a counter that keeps sets from overrunning the output buffer.** The pace already guarantees it: at most 7 of 8 places in use, by calculation and in simulation. An
  assertion watches it.
- **Left:** copying rows between strips, about 20,000 cycles (12%), limited by the 4 bytes per cycle of the requantizers. Avoiding it needs 1.6KB more than is free.

## 2026-12-31 — Faster loading on Caravel, and visual wake words on the whole chip

Firmware only, simulated with Caravel's RTL (`bench/caravel/run_caravel_test.sh vww`), everything on Caravel's 40MHz clock. **One photo, the right answer.**

| | Time |
|---|---|
| Program and network, once (48KB) | 25.3ms |
| Writing one image (27.6KB) from the flash | 15.4ms (22.5ms in the first version) |
| Our core and accelerator, 162,800 cycles | 4.1ms at 40MHz; would be 1.3ms at 125MHz (typical, 1.80V, 25C) |
| **One image, start to answer** | **19.5ms** |

- **The flash is the limit, not our chip:** 79% of the time here, over 90% with our core at 125MHz. Its one data line at 20MHz needs 11ms for an image at the very least.
  An image that Caravel's core already has in hand would take about 2.6ms (15 clocks a word, measured on 2026-12-30). A camera has not been considered.
- **Why the first version was slower:** Caravel's core fetched the code around the copy loop from the same flash, once per image row, which interrupts
  the reading. That function now runs from Caravel's RAM.
- **The faster flash clock is a risk on a real board**, so the firmware tests it and goes back if words differ. Checked with a data line that fails at the
  fast clock (`flash_fallback`). Not tried on a board.
- **Checked again with the changed firmware:** keyword spotting (one input, 0 wrong, 58,875 cycles) and `soc_smoke`. Two photos were not run on the whole
  chip; 60 passed on our design alone.
- **New: `bench/icarus/run.sh`** runs our design alone in the simulator of the whole-chip runs, which knows unknown values; both networks pass. In visual wake words' first
  pass the accelerator writes unknown data: rows above the image, computed from memory not yet written and overwritten later.

## 2026-12-31 — Layout with 4KB + 64KB: netlist checked, first floorplans

- **Synthesized gates are right:** keyword spotting (4 inputs) and visual wake words (1 photo, 162,802 cycles), 0 wrong from three random power-up states each.
  `bench/gls/run_accel_gls.sh` now runs both.
- **The gate check itself was wrong first.** Its data latches opened at the clock edge, where a register still reads the old value, so visual wake words failed.
  They were meant to change when the clock closes, but the pattern missed names that end in a space. Keyword spotting doesn't notice, so earlier passes hid it.
- **Floorplans for 17 SRAMs**, each placed and roughly routed (the same short run, tracks over the limit):

| | Over the limit | Wire after global placement |
|---|---|---|
| 17th block above the lower row, left | 148 (the full run gives up) | 4.98m |
| A: the same on the right, program block in between | 8 | 4.79m |
| C: program block in the 17th place | 184 | 4.90m |
| T: ten blocks above, seven below | 0 | 4.88m |

  The first one gathers the wires of four data blocks at one spot. **A is taken.** With the clock tree, first repair
  and estimated wires, clocked at 12.5ns:

| | -40C, 1.60V: slowest path | -40C, 1.95V: hold | Wire |
|---|---|---|---|
| **A** | **14.1ns** | **+0.04ns** | **8.95m** |
| T | 18.5ns | +0.07ns | 9.43m |
| `r11` at this stage | 15.1ns | -0.25ns | 8.53m |

## 2027-01-01 — Final layout with 4KB + 64KB (`m9`)

- **Result:** better than `r11` for the goal, so it takes its place: 5.5% less energy per keyword, 6% faster in the slowest corner, 2% more area with a third more
  data memory, and visual wake words runs. All sign-off checks pass. Figures: docs/nn_accel.md, "Final layout (`m9`)".
- **The first routing of floorplan A failed** at one crowded spot: antenna repair turned a clean layout into one with 81 violations, and a repair round of 555 edits
  crashed the router (diodes deleted while the router still pointed at them). Patching it was the wrong tool.
- **What worked was done before routing:** gates nothing reads removed, placement tidied, no diodes in advance. Estimated slowest path 13.3ns, 13.07ns on the real
  wires. The attempt before was estimated at 13.7ns and came out at 15.9ns.
- **Antennas:** a sub-agent, asked for an approach outside the flow, wrote a tool that puts diodes under finished wires and moves no other wire. Checked on the whole chip by LVS,
  device layers, metal rules and timing. The old repair did the rest.
- **One repair round** fixed all 57 slow edges and 14 overloaded outputs (15 buffers, 69 edits, 98 straightened wires). A tie cell too close to an `and3_1` was moved by one site;
  turning it round had not helped.
- **Power measurement corrected:** `chip_power.sh` let latches change at the clock edge itself, and visual wake words got a wrong output. The gates were right, the script was not.

## 2027-01-01 — The steps that made `m9` are in the flow

- **Three OpenLane steps,** chosen in `config_accel.json`: `RiscvCpu.TidyPlacement` before global routing, `RiscvCpu.RemoveUnreadGates` before detailed routing,
  `RiscvCpu.DiodesUnderWires` after it. The old antenna repair follows and gets what is left. The other configs are unchanged.
- **Tested on saved layouts, not with a whole new run:**
  - Tidy, on the placement before `m9`'s: 7,866 unread gates and 9,854 early diodes out, half-perimeter wire 4.5% shorter. No kept cell changed type or net, none reads a
    removed gate, no register, clock cell or SRAM moved. Global routing after it: 0 tracks over the limit.
  - Diodes, on `m9` without its 2,659: 1,501 antenna nets to 26 in 51 seconds, the same 1,538 edits as the original script. The old repair then reached 0 antenna nets
    and 0 routing violations in one round. Layout against netlist matches (459,113 cells), KLayout's device layers: 0 violations.
  - A round of edits through all routing steps: made once, 0 violations, 0 antenna nets.
- **Don't delete cells from a routed database:** the router keeps access points for them and crashes when it writes its result. Delete the access points first.

## 2027-01-01 — Accuracy on the official test sets; license

- **Correction:** these notes and the plan said that the test pictures can't be reached from here. MLPerf's ready-made 96x96 files can't (silabs.com is blocked),
  but its list names 1,000 photos of COCO 2014, and those can. All 1,000 were found.
- **Visual wake words: 84.8%.** The way of shrinking matters little: whole picture, bilinear 84.8%, bicubic 83.6%; centre square 84.8%. So MLPerf's own files may give
  a slightly different figure. The network misses a quarter of the people (76.2% found); that is the trained network's doing, not the chip's.
- **Keyword spotting: 90.10%,** the same as on 2026-12-21, with MLPerf's labels in the same order. New: all 4,890 clips ran on the accelerator, not only 60 generated inputs.
- **Real clips take 53,880 cycles on average, not 53,061.** The accelerator's part is the same for every input; the softmax on the core skips outputs far below the largest,
  and the two sets differ there. Comparisons between versions of the design stay valid, since each used the same 60 inputs. Energy was measured on one
  input, so it can be off by about as much.
- **The check can fail:** one altered expected output among 5 clips was reported.
- **License: Apache-2.0** (owner's decision), like OpenLane, Caravel and MLPerf Tiny. THIRD_PARTY.md lists what came from elsewhere. ChipFoundry's SRAM was never in the
  repository's history and is not covered.

## 2027-01-01 — Files from before the chip removed

Owner's request. The last commit that has them is `2eac1f0`; paths in older entries refer to it. 26MB less in a checkout (git's history keeps them).

- **Removed:** the single-cycle core with its memories, tops and testbenches; the layouts of single blocks and of the core alone; the OpenRAM SRAMs with
  their characterization; the gate simulation of the core alone; the F4PGA Makefile; `sw/examples`.
- **Kept on purpose:** `alu.sv` and `regfile.sv`, the reference in `tb_ex_alu` and `tb_regfile_pipelined`; `dmem.sv`, still a memory option of the core;
  `fpga_top_pipelined`, the core alone on the FPGA; `bench/refcores`; `asic/unit_timing`.
- **Moved:** `magic_drc_bb.sh` to `asic/flow/`, now with the chip as its default top.
- `run_arch_test_sweep.sh` now tests the pipelined core by default.
- **Checked afterwards:** 18 testbenches, arch-test 47 of 52 as before, both networks, the whole user design, the clock switch, WFI, the accelerator against its model, and 60 random
  programs with the same results and cycles as the old tree. In the RTL only comments changed.
- **Found on the way:** `run_arch_test_sweep.sh`, `sim/Makefile` and the SRAM option of `tb_core_pipelined_misalign` didn't build any more, since the chip's SRAM came in. Fixed.

## 2027-01-01 — Ready for a submission, and for the first chips

- **Whole chip with its final gates** (`bench/caravel/run_caravel_test.sh gates`, `GL=1`): our part and Caravel's, management core included. Result: docs/caravel_soc.md.
  - Icarus Verilog doesn't finish compiling nets with 500,000 supply pins: the cells get constant supplies, and filler cells are left out. LVS checks the supplies.
  - The older test needs 33ms of simulated time, 97% of it text on the UART. The new one reports over the bus and takes 2.2ms. It loads and runs the small program
    the real way; keyword spotting goes straight into the SRAM models.
  - **Our gates with unknown power-up values stop at the first function return.** `cp_ras`'s pointer has no reset on purpose (a wrong guess is corrected), and the source sets it
    to 0 in simulation only. In gates an unknown address never clears. Not a fault of the chip: with random power-up values it runs on, as in `bench/gls`, and the new test uses those.
- **First-test program for the evaluation board** (`sw/bringup`, docs/bringup.md): memories, core, both networks, speed at 1.8V, power. Simulation found that it
  would have trapped at start: short texts landed in a section the linker file leaves out, which put the initial data at an odd address. The build now checks that.
  Simulation also found: Caravel's clock divider stops until a reset when set to 1 (undivided is 0), so every speed from 110MHz would have hung; a failed run
  could have passed on an earlier run's results. With a planted stuck address bit the program reports the wrong words and fails the later steps.
  In Caravel's simulation model the clock generator makes only 169 to 214MHz; below that it runs at 169, whatever is asked. So measure the clock, don't trust the setting.
- **Submission folder** (`make_submission.sh`, docs/submission.md), checked with ChipFoundry's upload tool's own code, offline. Their newest checker crashes on a compressed
  layout, so the folder has it uncompressed.

## 2027-01-02 — The board program's text over the real serial port; energy on real clips

- **Two mistakes in the board program, seen only with the real UART:** it switched the pin over before the UART was on, so the first text came out garbled;
  and it changed the clock with up to 16 characters still stored in the UART, which garbled the end of the speed test's "start" lines, from which `host.py`
  times the clock. Both fixed. The chip is not affected.
- Visual wake words, the speed test and the power loops now pass in simulation over the UART (docs/bringup.md).
- **Energy of keyword spotting on real clips: 89.7µJ**, 4% below the generated input's 93.7µJ (docs/metrics.md). The README and the comparison use the real clips.
- Two runs of `run_caravel_test.sh` started together used to overwrite each other's program. They now take turns until they simulate.
