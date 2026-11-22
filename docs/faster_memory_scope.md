# Faster data memory — scoping (2026-11-21)

With `LOAD_FMT_WB` (2026-11-19), the ASIC is limited at TT and SS by the
data SRAM macro's own minimum period, from SPICE characterization
(asic/dmem_sram/char):

| Corner | SRAM min period | The rest of the layout meets | Gain if the memory were not the limit |
|---|---|---|---|
| TT | 5.605ns (≈178MHz) | ≈5.55ns | **≈1%**: the core logic is already at the same point |
| SS | 14.375ns (≈69.6MHz) | ≈11.3ns (EX ALU → `result_mem`) | **≈27%** (→ ≈88MHz guaranteed) |

**So a faster memory raises the guaranteed (SS) number, not the typical
one.** TT needs core-logic work too (the EX path, as before), which is
cheaper to do once the memory isn't in the way at SS.

## Options

### 1. A smaller or differently organized OpenRAM macro
- The 1KB macro is 128 rows × 64 columns, with 2 words per row. A macro's
  cycle is dominated by its bitline swing and sense timing, which grows with
  the number of rows. Fewer rows per bitline (e.g. 64 rows with a 4-word
  column mux, or two 512B macros banked by an address bit) should shorten it
  (*expected, not measured*).
- **We now have the whole toolchain:** OpenRAM 1.2.50, our netlist fixes,
  trimmed SPICE characterization, and an SS/TT/FF signoff flow.
- **Cost:**
  - generating a new macro with OpenRAM's layout flow (Magic/Netgen DRC and
    LVS of the macro itself, which the published macros needed several fixes
    for, per the 2021 logs);
  - characterizing it (~1–2 days of compute per corner with the PC awake);
  - re-integrating it.
- **Payoff:** unknown until characterized; plausibly the most area-efficient
  route.
- **Side benefit:** the GEMM accelerator's scratchpads need the same thing
  (macros other than the two published sizes), so this work is shared.

### 2. A word-organized flip-flop or latch array (our own RTL)
- A 256 × 32-bit array (8,192 bits) with a write-enable decode and a 256:1
  read mux per bit, as OpenLane standard cells.
- *Estimates:*
  - area ≈ 0.25–0.4mm², about 1.3–2× the SRAM macro (0.191mm²);
  - TT read ≈ 1.5–2.5ns, comfortably inside the core's 5.55ns;
  - at SS, probably faster than the 14.4ns macro, though the read mux spans a
    large area, and the EX-path-like wire load would need measuring.
- **History:** an early *byte*-organized flop memory (a 1024:1 read mux) failed
  timing (design-notes, 2026-10). A word-organized array is a 4× smaller
  mux, and the core's register file is already this kind of structure.
- **Risk:** low. It's plain RTL, simulated like `dmem.sv`, and fully visible
  to STA (no characterization trust issue at all, which is itself a real
  advantage: its timing is the standard-cell library's own).
- **Doesn't scale:** fine for the core's 1KB, too big for tens of KB of
  accelerator scratchpad.

### 3. DFFRAM (efabless/OL-DFFRAM, standard-cell RAM macros)
- Pre-hardened 128/256/512 × 32 macros. The 256×32 (1KB) is
  1153.8 × 536.0µm ≈ **0.62mm²**, about 3.2× our SRAM macro.
- Its published timing table lists T_C(min) 25ns (corner and definition not
  stated). That is not obviously faster, and needs reading in detail.
- *Not recommended* over option 2, which is the same idea, sized for us and
  timed by us.

### 4. Clock the SRAM at half rate
- The core runs at its own limit, and the memory is accessed over two core
  cycles, every other cycle.
- At TT this gains nothing, since the core and memory are matched. At SS the
  core could run at ≈11.3ns with the SRAM at 22.6ns. That gives the same
  ≈27% gain as option 1, but costs load/store throughput (every access
  2 cycles; ~25–30% of CoreMark's instructions are loads/stores) and adds a
  multicycle path to constrain.
- *Not recommended:* worse than options 1–2 on both IPC and complexity.

## Recommendation
- **Short term:** option 2, a word-organized flop array for the 1KB data
  memory, behind the existing `dmem` interface as a third `USE_*` choice. It's
  cheap to build, its timing is fully trustworthy, and it should lift the
  guaranteed frequency ~27% (to ≈88MHz), at the cost of ~0.1–0.2mm²
  (*estimates*, to be measured).
- **Longer term:** option 1, shared with the accelerator's scratchpad needs.
  Do it when the accelerator's memory sizes are known.

Sources: macro sizes from ~/tools/sky130_sram_macros LEFs;
[efabless/OL-DFFRAM](https://github.com/efabless/OL-DFFRAM); our
characterization in asic/dmem_sram/char and design-notes 2026-11-10 → 19.
