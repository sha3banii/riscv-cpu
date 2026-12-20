# M extension — integration design (2026-12-20)

How MUL/MULH/MULHSU/MULHU and DIV/DIVU/REM/REMU fit into core_pipelined.
The multiplier unit itself is done and verified (`rtl/mul_unit.sv`, step 1);
this note covers the pipeline changes, for review before they're made.

## Encoding

All eight are R-type, opcode `0110011` (the same as ADD/SUB), told apart by
**funct7 = `0000001`**. funct3 selects the operation:

| funct3 | 000 | 001 | 010 | 011 | 100 | 101 | 110 | 111 |
|---|---|---|---|---|---|---|---|---|
| op | MUL | MULH | MULHSU | MULHU | DIV | DIVU | REM | REMU |

## Multiply: where it sits

```
        ID              EX                  MEM                      WB
 decode M op ─▶  mul_unit stage 1  ─▶  mul_unit stage 2  ─▶ MEM/WB register
 (signs, hi)     (byte products,        (finish the tree,       (result as a
                  3 tree layers)          final add, hi/lo)       normal flop)
```

- **ID:** the decoder recognizes funct7 = `0000001` and derives three
  fields from funct3: a_signed, b_signed, hi. They travel in the ID/EX
  register like the other decoded fields, plus a control bit `mul_ex`
  that is bubbled and killed like `mem_read_ex`.
- **EX:** the unit's stage 1 takes the **forwarded** rs1/rs2, so a multiply
  sees forwarded values like any ALU op. The multiplier gets its own
  copy of the forwarded operands (the `DUP_CRITICAL` technique already used
  for the adder and the AGU): each operand bit drives ~64 gates in the
  multiplier, and hanging that load on the shared operand nets would slow
  the ALU, the branch comparator and the AGU.
- **MEM:** stage 2 produces the result late in the cycle (~4.4ns of 5.6).
  It replaces `result_mem` on the way into the MEM/WB register.
- **WB:** from then on the product is an ordinary registered result: it's
  written to the register file, and the WB→EX bypass can forward it.

## Multiply: hazards

The product doesn't exist until the end of MEM, so an instruction that
needs it right away can't get it through the EX/MEM bypass.

| Consumer distance | What happens | Cost |
|---|---|---|
| next instruction | held in ID one cycle (the existing load-use stall, extended to "load *or multiply* in EX"); then it forwards the product from WB | **1 cycle** |
| two or more later | normal WB→EX forwarding, or the register file | 0 |

This is **better than I said earlier** ("waits like a load's consumer, 2
cycles"). A load's value is formatted *in* WB under `LOAD_FMT_WB`, so it
isn't a flop yet and can't be forwarded from WB. The product is registered
at the end of MEM, so it can be forwarded from WB like any ALU result.
Multiplies cost 1 cycle when used immediately, in both the ASIC and the
FPGA configuration.

What doesn't change: a multiply is never forwarded from MEM (the stall
guarantees no consumer is in EX then), the same invariant loads already
rely on.

## Multiply: as built (step 2, 2026-12-20)

Two things changed from the plan above once the real layouts were timed:

- **ASIC (`LOAD_FMT_WB=1`): the final add moved to WB.** In the routed
  layout, stage 2 plus the result mux into the MEM/WB register took 6.2ns
  at TT, not the ~4.4ns the standalone estimate gave (≈154MHz typical
  instead of ≈178). `mul_unit` now has `FINAL_LATE`: the carry-save tree
  finishes in MEM, the last sum/carry pair is registered, and the
  Kogge-Stone add and hi/lo select run in WB, feeding the non-load input
  of the load formatter. A multiply in MEM is then a "late result" for
  `cp_decode`'s existing second stall cycle, exactly like a load:
  **2 cycles** when the next instruction uses the product (so the "better
  than a load" claim above holds only for the FPGA build). It costs 2% of
  CoreMark/MHz (2.184 → 2.140).
- **FPGA (`LOAD_FMT_WB=0`): four 17×17 DSP multiplies, not one 33×33.**
  Vivado built a single `*` as four DSPs chained inside one cycle
  (6.2ns). The split version registers the four products in the DSPs and
  adds them in MEM with two chained adds (the low 16 bits and the
  `ah·bh·2³² + al·bl` part need none). The multiplier also gets its own
  forwarding copy on the FPGA, so it can sit next to the DSP column. Still
  1 cycle when used immediately. Remaining limit: the forwarded operand
  into the DSP inputs, ≈164MHz post-route, so the board clock drops from
  180 to 160MHz.

Tried and reverted: moving the third carry-save layer from EX to MEM in
the ASIC version. The routed TT path got worse (6.06 vs 5.64ns). The EX
half's real limit is operand fan-out (each operand bit drives ~33 gates,
≈1.2ns of buffer tree), not the layer count.

## Divide: original plan (superseded by "as built" below)

A radix-2 divider: one quotient bit per cycle, 32 cycles plus a cycle to
start and finish. The spec's special cases give fixed results, never
traps:
- **divide by zero:** quotient = all ones (−1 / 2³²−1), remainder = the dividend;
- **−2³¹ ÷ −1:** quotient = −2³¹, remainder = 0.

**The new control: hold EX while the divider runs.**

```
   IF/ID frozen       EX holds the DIV       MEM/WB keep draining
 (pc_we = 0,        (ID/EX not updated,      (a bubble enters EX/MEM
  imem hold)         divider counting)         each cycle)
```

1. **Start:** when a (not killed) DIV/REM reaches EX, the divider captures
   its operands. They must be captured, because the forwarding sources
   (MEM, WB) move on while EX waits.
2. **While busy:** `ex_hold` freezes fetch and decode like a load-use
   stall does, and stops the ID/EX register from loading, so the divide
   stays in EX. A bubble enters EX/MEM each cycle, so the older
   instructions in MEM and WB finish normally.
3. **Done:** the quotient or remainder becomes the EX result
   (`result_ex`), and the divide moves on like an ALU op. Its result is
   forwarded normally from then on, so a divide costs its ~33 cycles and
   nothing more.

Why this is safe:
- **No redirect can happen during the hold.** Only EX redirects (`flush`),
  and EX holds the divide. A prediction in ID is suppressed by the hold,
  as it is by a load-use stall.
- **A killed divide never starts:** its control bit is masked by
  `ex_killed` like every other.
- **The hold must take priority over the load-use stall for the ID/EX
  register:** keep the divide, don't insert a bubble. That interaction is
  the main thing the directed tests target.

## Divide: as built (step 3, 2026-12-20)

The hold-in-EX plan above was replaced by a simpler scheme that reuses
the load-use stall. Holding the divide in EX would have needed an enable
on every ID/EX data flop (~200), i.e. a mux on the decode→execute paths.

```
cycle:   S (start)      S+1 .. D-1          D (done)            D+1        D+2
EX:      DIV            bubbles             bubble              next instr
divider: capture a,b,rd  PREP, 32 x ITER, FIX  result register valid
front:   stalled ───────────────────────────── stalled          released
EX/MEM:  bubble (DIV writes nothing)            ← result + DIV's rd injected
```

- **Start (S):** the divide's one cycle in EX. `div_unit` captures the
  forwarded operands (the multiplier's operand copies), and `cp_execute`
  keeps its rd. The divide itself continues into MEM as a bubble
  (`reg_we_mem` masked).
- **Hold:** `cp_decode`'s `stall` = load-use stall OR `div_hold`
  (`div_ex || div_busy || div_done`). That is the load-use stall's own
  mechanism: PC, instruction register and IF/ID held, bubbles into EX,
  predictions in ID gated. Older instructions in MEM and WB drain.
- **Done (D):** the EX/MEM register takes `rd = div_rd`, `reg_we = 1` instead
  of EX's bubble; in MEM the divider's result register replaces
  `result_mem` (`result_late_mem`). The stall drops, the next instruction
  enters EX at D+1, when the divide is in WB, and takes the value from the
  WB bypass.

A divide costs 37 cycles (36 in the divider, plus the one before the next
instruction can use the result), whether or not the next instruction
needs it. No new forwarding logic; nothing is added to the ALU path.

Assertions: no instruction in EX while the divider works or presents its
result; a divide's result is never forwarded from MEM.

## Verification

- **Unit:** `tb_mul_unit` (done); a `tb_div_unit` with divide-by-zero,
  overflow, signs and random operands against a reference.
- **riscv-arch-test:** the 8 rv32i M tests, built for this core's memory map.
- **Sail co-simulation** (Sail implements M):
  - CoreMark built `rv32im`;
  - the arch tests;
  - the random generator extended to emit M ops, including multiply and
    divide results feeding the next instruction, loads, stores and branches,
    and divides next to taken branches and stalls.
- **The existing regression in all configurations:** must stay
  cycle-identical when no M instruction executes.
- **Timing:** the full ASIC flow and `period_sweep.sh` (the multiplier's EX
  stage is the one to watch); the FPGA build with DSPs.

## Expected result

CoreMark (`rv32im`): ≈480–490K cycles, **≈2.0–2.1 CoreMark/MHz** (from 0.92),
with the clock unchanged. Cost: ≈0.05mm² for the multiplier plus a small
divider on the ASIC; ≈4 DSP blocks on the FPGA.
