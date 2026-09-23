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
