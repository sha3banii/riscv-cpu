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
