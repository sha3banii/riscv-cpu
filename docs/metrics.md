# Benchmark Dashboard

## Milestone Template
Copy this block per milestone.

## Milestone: <name> — <date>
Correctness:    riscv-tests __/__ , riscv-arch-test PASS/FAIL
CoreMark/MHz:   
Fmax (FPGA):    
Absolute MIPS:  
IPC:            
LUT usage:      / 20,800 (  %)
FF usage:       / 41,600 (  %)
BRAM usage:     
Power:          
Notes:

## Milestone: rv32i/I riscv-arch-test sweep — 2026-10-17
Correctness:    riscv-tests not yet run, riscv-arch-test 44/44 PASS (rv32i/I + rv32i/Misalign; full ELF list/per-test cycle data in docs/design-notes.md's 2026-10-17 entries)
CoreMark/MHz:   not yet measured
Fmax (FPGA):    not yet measured -- core.sv has no synthesis-visible I/O yet (synthesizes to nothing standalone, see design-notes.md 2026-10-03 entry); real FPGA wrapper work agreed but not yet done
Absolute MIPS:  n/a (no Fmax yet to convert cycle counts into wall-clock time)
IPC:            varies by test's instruction mix -- I-nop-00: 215/217=0.99 (near-ideal, almost no loads); I-add-00 (load-heavy): 3399/4577=0.74; full per-test table in design-notes.md
LUT usage:      not yet measured for the full core -- only pre-place&route standalone submodule numbers exist (regfile 831 LUT/992 FF, alu 461 LUT, decoder 6 LUT; see design-notes.md 2026-10-03 entry). Not comparable to a real full-core number yet.
FF usage:       see above -- submodule-only
BRAM usage:     n/a (imem/dmem are flip-flop arrays in simulation; no BRAM inference attempted)
Power:          not yet measured
Notes: Reference point once a real full-core LUT number exists: PicoRV32's own published "regular" config on Xilinx 7-series is 908 Slice LUTs (48 as memory), ~250MHz Fmax -- same FPGA family as our Arty A7-35T target, so directly comparable once we have our own number.

## Milestone: core_pipelined.sv (5-stage, forwarding + early branch resolution) — 2026-10-17
Correctness:    riscv-tests not yet run, riscv-arch-test 44/44 PASS (same rv32i/I + rv32i/Misalign set as the single-cycle core, via tb_riscv_arch_test_pipelined.sv). One real bug found and fixed getting here -- a forwarding gap for producer/consumer pairs exactly 3 instructions apart, fixed via regfile.sv's BYPASS_EN rather than more forwarding paths; see design-notes.md's 2026-10-17 entry.
CoreMark/MHz:   not yet measured
Fmax (FPGA):    not yet measured
Absolute MIPS:  n/a (no Fmax yet)
IPC:            cycle counts directly comparable to the single-cycle core's own sweep, instruction-for-instruction same programs: I-add-00 4577->4199 cycles (load-heavy test improves -- load-use is now free via forwarding instead of costing a stall), I-jal-00 16372->16656 (roughly flat/slightly worse -- JAL stays EX-resolved this round, unoptimized, still pays its full 2-bubble penalty every time), I-nop-00 217->231 (pipeline fill overhead dominates on a short, low-hazard program). Full per-test table in design-notes.md.
LUT usage:      not yet measured -- same "no synthesis-visible I/O" gap as the single-cycle core (fpga_top.sv only wraps core.sv so far); a pipelined equivalent hasn't been attempted yet. This was the original motivation for pipelining at all (imem's registered read should finally let BRAM inference succeed) but closing that loop is still open.
FF usage:       not yet measured, same reason
BRAM usage:     n/a in simulation (imem_pipelined/dmem are flip-flop arrays); whether synthesis actually infers real BRAM now that the read is registered is exactly the open question above
Power:          not yet measured
Notes: Pipelining was scoped and built in 3 stages (plain staging -> stall-only correctness -> forwarding + early branch resolution), each with its own regression; full story in design-notes.md's 2026-10-17 entries. core.sv (single-cycle) remains the default everywhere else in the project -- core_pipelined.sv is additive, not a replacement, and nothing that passed against core.sv was put at risk building it.

## Milestone: first real CoreMark/MHz — 2026-10-18
Correctness:    riscv-tests still not run (see 2026-10-17's entry on why -- needs Zicsr/traps this core doesn't have). riscv-arch-test 44/44 PASS (unchanged, not re-run this milestone). CoreMark itself: single-cycle core.sv halts correctly, err=0 (exact match against CoreMark's own built-in known-good reference CRCs) -- see design-notes.md's 2026-10-18 entry for the full port story and two real bugs found getting here.
CoreMark/MHz:   **1.218233** (core.sv, single-cycle, ITERATIONS=1, -O2, rv32i/ilp32, 820861 cycles). Against CLAUDE.md's reference ladder (SERV ~0.14, PicoRV32 ~0.9, VexRiscv small/full 1.4/3.9, SiFive E31 ~3.5, Apple M4 ~2.7): already between PicoRV32 and VexRiscv-small, without a pipeline. core_pipelined.sv's own number is NOT yet valid -- halts (after a real bug fix, see design-notes.md) but with err=3, meaning core_bench_matrix/state never actually ran; a second, different, not-yet-root-caused bug. Not reporting a pipelined CoreMark/MHz number until that's resolved -- a cycle count from a run that's known to have skipped work isn't a real measurement.
Fmax (FPGA):    not yet measured (Vivado install done 2026-10-18; license activation still pending -- see design-notes.md)
Absolute MIPS:  n/a (no Fmax yet)
IPC:            n/a for CoreMark specifically (mixed workload, not a single-instruction-type test) -- see design-notes.md for the per-category riscv-arch-test IPC table instead
LUT usage:      not yet measured -- Vivado is installed and runs (locale workaround documented in design-notes.md, no root needed) but needs a license activated through the Xilinx account web portal before synthesis can run; blocked on that as of this entry
FF usage:       same as above
BRAM usage:     same as above
Power:          not yet measured
Notes: This is CLAUDE.md's own named primary metric, measured for the first time this milestone. The single-cycle result is a genuine, validated data point (CoreMark's own reference-CRC check passed, not just "ran without crashing") -- safe to cite. The pipelined result is explicitly NOT safe to cite yet, and is deliberately left blank above rather than reported with a caveat buried in prose.

## Milestone: first real Vivado synthesis numbers — 2026-10-18
Correctness:    unchanged from above (riscv-arch-test 44/44 PASS both cores, CoreMark single-cycle verified, pipelined CoreMark still open)
CoreMark/MHz:   unchanged from above
Fmax (FPGA):    not yet measured -- place/route hasn't succeeded yet (see LUT usage below); timing numbers need a design that actually fits first
Absolute MIPS:  n/a
IPC:            unchanged from above
LUT usage:      **Core logic only (dmem shrunk to a 16-byte placeholder to isolate the number -- see notes): core.sv 1598 LUT (7.7%), core_pipelined.sv 3182 LUT (15.3%)**, both via real Vivado synth_design against xc7a35tcsg324-1, not estimated. core.sv's full-system build (dmem at its real 1024-byte default) does NOT fit: 35624 LUT needed (171%) -- place_design fails outright. Root cause confirmed directly from the synthesis log, not guessed: dmem.sv's write process issues multiple independent `mem[addrN]<=` writes per clock in one process (up to 4, for a word store spanning 4 bytes), which Vivado's own warning says blocks BRAM/DRAM inference entirely -- every byte becomes its own flip-flop with per-byte write-enable comparator logic, scaling ~linearly with size instead of logarithmically. 256-byte dmem fits (11608 LUT, 55.8%) as an intermediate data point. See design-notes.md's 2026-10-18 entry for the full scaling experiment (16/256/1024 bytes) and why the obvious BRAM-friendly fix (word array + byte-write-enable) isn't a safe drop-in -- it would break riscv-arch-test's own Misalign-sw-00.S, which tests a word store that genuinely crosses a word boundary (`sw x8, 1(x14)`), currently passing.
FF usage:       core.sv 697 FF, core_pipelined.sv 1744 FF (same 16-byte-dmem isolated runs as above)
BRAM usage:     **core_pipelined.sv: 1 RAMB18E1 -- imem_pipelined.sv's registered read successfully inferred real Block RAM with Vivado.** This is the direct payoff of the 2026-10-17 pipelining work, which registered imem's read specifically to enable this after F4PGA/Yosys could never do it (see those entries) -- confirmed here with the tool that can actually demonstrate it, not assumed. core.sv's own imem (still combinational read) gets 0 BRAM tiles, as expected and already documented.
Power:          not yet measured (needs a routed design; place/route hasn't succeeded on the full-size build yet)
Notes: License activated 2026-10-18 (Vivado Basic Tier, node-locked, via the user's Xilinx account -- see design-notes.md for the exact steps, since the portal's naming has changed since most published guides were written). These core-logic-only numbers (1598 / 3182 LUT) are the most apples-to-apples comparison available against PicoRV32's published 908-LUT "regular config" number on the same FPGA family -- 1.76x and 3.5x respectively, respectable for first-pass, unoptimized designs. A full board-capable build (real dmem size, e.g. enough for CoreMark) is blocked on resolving dmem's write-pattern issue, which is flagged as an open architectural decision in design-notes.md rather than a tooling gap -- it has real pipeline-timing implications (misaligned stores crossing word boundaries would need a multi-cycle path), not a local one-file fix.

## Milestone: dmem.sv rewritten for BRAM inference; first real routed numbers for both cores — 2026-10-18
Correctness:    **riscv-arch-test 39/44 PASS (down from 44/44), both cores** -- the 5 failures are exactly Misalign-lh-00, Misalign-lhu-00, Misalign-lw-00, Misalign-sh-00, Misalign-sw-00, identical on core.sv and core_pipelined.sv, and expected: dmem.sv no longer supports a misaligned access that spans two different 4-byte words (RISC-V's own spec permits this -- Load/Store Address Misaligned trap exceptions exist for exactly this reason; this core has no trap infrastructure yet, so the crossing case is simply not performed rather than trapped). Nothing else regressed. See design-notes.md's 2026-10-18 entry for the full rationale and verification.
CoreMark/MHz:   **Unchanged** -- core.sv: 1.218233 (820861 cycles, err=0), bit-identical to before the rewrite. core_pipelined.sv: still not a valid number (halts at cycle 29884 but err=3, a separate pre-existing bug, also unaffected by this change).
Fmax (FPGA):    **core.sv: ~84.8MHz (WNS=-1.791ns @ 100MHz). core_pipelined.sv: ~51.7MHz (WNS=-9.329ns @ 100MHz)** -- both real, routed numbers (xc7a35tcsg324-1, board's native 100MHz constraint from fpga/arty_a7_35t.xdc), neither meets 100MHz as-is. The pipelined core's Fmax being *lower* than the single-cycle core's is the headline finding: its critical path runs from a dmem BRAM read, through load-data extraction and forwarding, through the early-branch-resolution hazard/flush network, to the PC register -- 27 logic levels in one cycle. This is the first time this core has ever reached place & route (previously blocked by the same dmem LUT-budget failure core.sv hit), so it's a new finding, not a regression. See design-notes.md for the full critical path.
Absolute MIPS:  n/a (needs a timing-closed design; current Fmax numbers are below-constraint, not sign-off numbers)
IPC:            unchanged from prior milestones
LUT usage:      **core.sv: 1042 Slice LUTs (5.01%). core_pipelined.sv: 2393 Slice LUTs (11.50%).** Both with a real, CoreMark-capable 64KB dmem (not a placeholder) -- post-route numbers, not estimates. core.sv's is near PicoRV32's published 908-LUT reference on the same FPGA family.
FF usage:       **core.sv: 541 Slice Registers (1.30%). core_pipelined.sv: 1588 Slice Registers (3.82%).**
BRAM usage:     **core.sv: 16 RAMB36E1 (32%). core_pipelined.sv: 16 RAMB36E1 + 1 RAMB18E1 (33%, 16.5 tiles)** -- confirmed via report_utilization, not estimated. No RAM-inference warning in either synthesis log (compare to earlier today, where dmem's old byte-indexed array produced one and fell back to flip-flops entirely). core_pipelined's extra RAMB18E1 is imem_pipelined's own, already-confirmed-working BRAM (2026-10-17's registered-read fix) -- both cores' imem and dmem are now real BRAM in the same design.
Power:          not yet measured (needs a timing-closed design)
Notes: This closes out the dmem LUT-explosion problem found earlier today (35624 LUT, 171% over budget, never mapping to BRAM at all) -- both cores now comfortably fit the Arty A7-35T's LUT and BRAM budget with a real, CoreMark-sized memory. Neither currently meets the board's native 100MHz; the pipelined core's critical path (dmem read -> forwarding -> early-branch hazard logic -> PC) is flagged as a new, substantive, not-yet-decided architectural item in design-notes.md, not something fixed unilaterally in this milestone.

## Milestone: core_pipelined.sv's first valid CoreMark/MHz — 2026-10-18 (cont'd)
Correctness:    riscv-arch-test unchanged (39/44 both cores, same 5 Misalign failures, identical cycle counts to before this fix -- confirms nothing already-correct moved). Fixed a second, parallel instance of the wrong-path-branch-hijacks-pc_next bug class: core_list_mergesort has two branches back-to-back, and when the first's flush_id fires, the second (still in ID one cycle later, same window flush/flush_d covers for EX-resolved redirects) could hijack pc_next with its own irrelevant conclusion. flush_id_d (already tracked, used elsewhere) was simply missing from flush_id's own gate. See design-notes.md's 2026-10-18 entry for the full trace.
CoreMark/MHz:   **core.sv: 1.218233 (unchanged). core_pipelined.sv: 1.044041 (957817 cycles, err=0, all 4 CRCs match core.sv's own independently-verified values) -- a real, valid number for the first time.** Lower than core.sv's, not higher -- honest finding: the pipeline currently takes MORE cycles for identical work (957817 vs 820861), not fewer. Consistent with the Fmax finding from earlier today (pipelined core's routed Fmax is also lower than single-cycle's) -- this pipeline implementation is not yet a clean win on either axis.
Fmax (FPGA):    unchanged from this milestone's earlier entry (core.sv ~84.8MHz, core_pipelined.sv ~51.7MHz) -- this fix wasn't re-synthesized; expected to not meaningfully change LUT/Fmax since it only adds one more term to two existing gating conditions, but not re-verified via Vivado as of this entry.
Absolute MIPS:  n/a (no timing-closed design yet)
IPC:            unchanged from prior milestones
LUT usage:      unchanged from this milestone's earlier entry (not re-synthesized after this RTL change)
FF usage:       unchanged from this milestone's earlier entry
BRAM usage:     unchanged from this milestone's earlier entry
Power:          not yet measured
Notes: Both of today's early-branch-resolution bugs (flush/flush_d gating, then flush_id/flush_id_d gating) and the still-open Fmax critical path touch the same hazard/flush subsystem -- real chance a future redesign of that logic improves cycle count and Fmax together rather than needing two separate efforts. That redesign is the next planned item (Phase 2), not yet started as of this entry.

## Milestone: core_pipelined.sv Phase 2 Fmax fix — 2026-10-18 (cont'd)
Correctness:    unchanged, 39/44 both cores, same 5 Misalign failures. CoreMark err=0 preserved (all 4 CRCs match core.sv's independently-verified values).
CoreMark/MHz:   **core.sv: 1.218233 (unchanged). core_pipelined.sv: 0.960073 (1041587 cycles, down from 1.044041/957817 cycles)** -- a real cost, not hidden: removing the EX-stage forward for branches (see design-notes.md) now also stalls the common "ALU result -> immediate branch" pattern, not just the rarer load-then-branch chain this fix specifically targeted.
Fmax (FPGA):    **core_pipelined.sv: ~69.4MHz (WNS=-4.400ns @ 100MHz), up from ~51.7MHz (WNS=-9.329ns) -- a real +34% improvement, measured via full place & route, not estimated.** core.sv unchanged at ~84.8MHz.
Absolute MIPS:  n/a (neither design is timing-closed yet)
IPC:            unchanged from prior milestones aside from the Misalign-test cycle counts ticking up slightly (the wider stall)
LUT usage:      core_pipelined.sv: 2373 LUT (11.41%), down slightly from 2393 -- essentially unchanged, confirms this was a timing fix, not a resource one.
FF usage:       core_pipelined.sv: 1588 FF (unchanged)
BRAM usage:     core_pipelined.sv: 16.5 tiles (unchanged)
Power:          not yet measured
Notes: **The real metric is CoreMark/MHz x Fmax (actual wall-clock CoreMark/sec), not either number alone -- checked, not assumed: core_pipelined.sv went from 54.0 to 66.7 CoreMark/sec, a genuine +23.5% net improvement, since the 34% Fmax gain more than offsets the 8.8% cycle-count cost.** Still behind core.sv's own ~103.3 CoreMark/sec -- this is real, measured progress, not a claim that the pipeline now wins overall. Root cause was a 3-instruction-deep same-cycle combinational chain (load -> use -> early-resolved branch); fixed by removing the EX-stage forward into branch comparison entirely and widening the existing load-specific stall to cover any EX-stage producer. The new critical path (imem's own registered read straight into decode/branch-comparison/redirect) is a more fundamental bottleneck, flagged as the next open item rather than chased further this round.

## Milestone: first full-core ASIC run (RTL to GDSII, core.sv) — 2026-10-21
Correctness:    riscv-arch-test unchanged (39/44, same 5 Misalign tests, no RTL changes this milestone -- this was a flow/tooling milestone, not an RTL one). LVS: 0 device/net/pin/property differences -- fully clean netlist-to-layout match, a real correctness result in its own right.
CoreMark/MHz:   unchanged (core.sv: 1.218233)
Fmax (FPGA):    unchanged (core.sv: ~84.8MHz on Arty A7-35T)
ASIC timing:    **Setup/Hold WNS/TNS: 0/0 (all four)** -- clean closure at the 25ns (40MHz) clock period used for this first baseline run, sky130, nom_tt_025C_1v80 corner (the only corner with real liberty data for the SRAM macro -- see design-notes.md).
Absolute MIPS:  n/a
IPC:            unchanged
LUT usage:      n/a for ASIC (see ASIC area below instead)
FF usage:       n/a for ASIC
BRAM usage:     n/a for ASIC (1 real sky130_sram_1kbyte_1rw1r_32x256_8 macro used directly)
ASIC area:      **0.81mm² (900x900um die), 245,112 um² instance area (190,713 macro + 54,400 stdcell), 31.5% overall / 9.3% stdcell-only utilization.** Against efabless ChipIgnite's 10mm² project area budget (CLAUDE.md): comfortable headroom for this minimal baseline (core.sv + 1KB dmem_sram only -- not a claim the full eventual design fits the same way).
Power:          **4.54mW total (3.16mW internal, 1.36mW switching, 0.019mW leakage)** -- first real power number for this project, sky130 nom_tt_025C_1v80 corner.
Notes: First time the complete core.sv has gone through OpenLane/OpenROAD end to end (previously only submodules: alu, regfile, dmem_sram). Real debugging required: a die-area/density mismatch and two separate OpenLane defaults (PL_TIME_DRIVEN/PL_ROUTABILITY_DRIVEN, then STA_CORNERS scoping + an inherited-but-never-reconsidered MAX_TRANSITION_CONSTRAINT) were each independently causing OpenROAD to consume 14+GB of RAM and destabilize the session -- all three traced to root cause via actual tool defaults and reported metrics, not guessed. Open items, not treated as blockers for this baseline: 13 net + 14 pin antenna violations (same known class as dmem_sram's own 2, just scaled up) and a Magic-vs-KLayout DRC discrepancy (2.8M vs 0 -- investigated, attributed to a systematic Magic/macro layer-mapping artifact given the repeating violation pattern and KLayout's independent clean result, not treated as 2.8M real violations). See design-notes.md's 2026-10-20/21 entry for the full story.

## Milestone: core_pipelined.sv Fmax fix, round 2 — 2026-10-22
Correctness:    unchanged, 39/44 both cores, identical cycle counts to before this fix on every test. CoreMark err=0 preserved.
CoreMark/MHz:   unchanged (core.sv: 1.218233, core_pipelined.sv: 0.960073) -- pure timing fix, no cycle-count change by design.
Fmax (FPGA):    **core_pipelined.sv: ~71.53MHz (WNS=-3.980ns @ 100MHz), up from ~69.44MHz (WNS=-4.400ns) -- a real +3.0% improvement, measured via full place & route.** core.sv unchanged at ~84.8MHz.
Absolute MIPS:  n/a (neither design is timing-closed yet)
IPC:            unchanged
LUT usage:      core_pipelined.sv: 2267 LUT (10.90%), down from 2373 (-4.5%) -- a real area win alongside the timing one.
FF usage:       unchanged
BRAM usage:     unchanged
Power:          not yet measured
Notes: Removed a redundant WB-forward comparator stage in the branch comparator's own forwarding mux (rdata1_id_fwd/rdata2_id_fwd) -- u_regfile's own BYPASS_EN already resolved the identical condition one level earlier; the mux was checking it again in series. Critical path's logic levels dropped substantially (23 -> 13), but route delay now dominates the path (68% of 13.814ns total, up from roughly even before) -- the remaining bottleneck is increasingly about physical placement/wire distance, not logic depth. A further candidate (narrowing u_alu_id from the full 10-op ALU to a dedicated 3-op comparator) was identified but not pursued this round given route delay now dominates -- an honest, data-informed call, not a dead end. Cumulative progress across both Fmax rounds: CoreMark/sec 54.0 -> 66.7 -> 68.7, still 66.5% of core.sv's own ~103.3.

## Tested and reverted: branches resolved in EX instead of ID — 2026-10-22
Hypothesis (early ID branch resolution was concentrating too much work into one pipeline stage, hurting Fmax) was tested by actually moving branches to resolve in EX like JAL/JALR, and measuring real Vivado place & route. Result: worse on both axes, not better.
CoreMark/MHz:   0.960073 -> 0.932457 (extra bubble cost on every taken branch, as expected).
Fmax (FPGA):    71.53MHz -> 66.97MHz (WNS -3.980ns -> -4.933ns) -- unexpected; the new critical path ran a load's value through dmem's BRAM read, the EX-stage forward mux, the branch compare, flush, and a second 32-bit add, straight into the PC register with no register boundary -- worse than ID's version of the same hazard, which stall_branch_on_ex_producer already protected against.
CoreMark/sec:   68.67 -> 62.44 -- a real regression, not assumed.
Notes: Reverted via `git checkout -- rtl/core_pipelined.sv` back to the round-2 committed state (b380be0). See docs/design-notes.md's 2026-10-22 "tested, measured, and reverted" entry for the full root-cause explanation. Round 2 (68.67 CoreMark/sec, 66.5% of core.sv's ~103.3) remains the best verified configuration.

## Milestone: static branch prediction (IPC fix) — 2026-10-22
Correctness:    riscv-arch-test 39/44 both cores (same 5 expected Misalign failures). CoreMark CRCs match, err=0, both cores.
IPC (corrected methodology): core.sv 0.931 (retired_o=!load_stall, every completed instruction). core_pipelined.sv: 0.734 (round 2, before this change) -> 0.755 (after) -- using real instruction count (cycles - bubble cycles), not the raw reg_we_wb-based retired_o, which undercounts branches/stores/fence and isn't comparable across the two cores' different retired_o definitions.
CoreMark/MHz:   core_pipelined.sv: 0.960073 -> 0.987515 (+2.9%). core.sv unchanged at 1.218233.
Fmax (FPGA):    not re-measured this round (architectural change was evaluated via simulation/cycle-count first, per explicit priority on IPC over Fmax).
Notes: Replaced early-ID branch resolution (round 2) with static branch prediction (backward=taken, forward=not-taken, 75.0% accuracy measured on real CoreMark branches) -- branches now verify in EX using already-proven forwarding, redirecting fetch speculatively in ID with no stall at all (stall_branch_on_ex_producer removed). Two real bugs found via riscv-arch-test hanging (not assumed away): (1) the ID-stage speculative redirect needed its own one-cycle bubble even for correctly-predicted branches, since one wrong-path fetch is always already in flight when the redirect fires -- fixed with predict_redirect_id_d, mirroring round 2's own one-bubble pattern; (2) the predicted-not-taken case was wrongly special-cased to pc_id+4 (which equals the current pc, freezing fetch) instead of falling through to plain pc+4. Both fixed and fully re-verified. Cost model (2 bubbles per JAL/JALR or mispredict, 1 per correctly-predicted-taken branch) confirmed to exactly match measured bubble cycles. Predictor accuracy (75%) is now the limiting factor on further IPC gains.

## Tested and reverted: dynamic (2-bit BHT) branch prediction — 2026-10-22
Hypothesis (a 256-entry, 2-bit saturating-counter dynamic predictor would beat the static backward=taken heuristic's 75.0% accuracy, improving IPC further) was tested in two variants and both measured worse, not better.
CoreMark/MHz:   static (baseline) 0.987515 -> MSB-threshold dynamic 0.981621 -> strongly-taken-only dynamic 0.979683. Both dynamic variants worse than static.
Mispredict events: static-equivalent 51,680 -> MSB dynamic 46,856 (fewer mispredicts, but more total "predict taken" events, each costing >=1 bubble even when correct) -> strongly-taken-only 57,405 (worse on both counts).
Notes: This pipeline's own cost structure is asymmetric -- predicting not-taken costs 0 bubbles when correct, predicting taken costs >=1 even when correct (the inherent ID-stage speculative-redirect wrong-path fetch), a misprediction costs 2 either way. Expected-cost breakeven is at a 2/3 taken-probability threshold, not the 50% a standard 2-bit counter's MSB implicitly uses -- raising the threshold to require the counter's single strongest state made it worse, not better, confirming CoreMark's branch mix (dominated by loop back-edges, already ~perfectly caught by the static heuristic) doesn't have enough headroom here for a dynamic table's own aliasing/training cost to pay for itself. Reverted via `git checkout -- rtl/core_pipelined.sv`. Static predictor (0.987515 CoreMark/MHz, 0.755 true IPC) remains the best verified configuration.

## Milestone: JAL early redirect — CoreMark/MHz crosses 1.0 — 2026-10-22
Correctness:    riscv-arch-test 39/44 (same 5 expected Misalign failures, zero timeouts). CoreMark CRCs match, err=0.
CoreMark/MHz:   core_pipelined.sv: 0.987515 -> 1.001362 (+1.4%; first time over 1.0). core.sv unchanged at 1.218233.
True IPC:       core_pipelined.sv: 0.755 -> 0.765 (real instruction count / cycles). Now 82.2% of core.sv's own throughput (up from 81.1%).
Fmax (FPGA):    not re-measured this round (per explicit priority on IPC over Fmax this session).
Notes: JAL's target (pc+imm) needs no operand and is unconditionally taken, so it now gets the same free early-ID speculative redirect a correctly-predicted branch does (1 bubble cycle instead of 2), at zero misprediction risk. JALR (still 2 cycles, needs rs1) is the next-largest unaddressed source -- a return-address-stack predictor for the common `ret` idiom is the standard next lever, not yet implemented. Cumulative bubble-cycle cost model (1*jal + 2*jalr + 2*mispredict + 1*predict_taken_correct) confirmed to exactly match measured bubble cycles.

## Milestone: return-address stack (RAS) for `ret` prediction — 2026-10-22
Correctness:    riscv-arch-test 39/44 (same 5 expected Misalign failures, zero timeouts). CoreMark CRCs match, err=0.
CoreMark/MHz:   core_pipelined.sv: 1.001362 -> 1.012981 (+1.2%). core.sv unchanged at 1.218233.
True IPC:       core_pipelined.sv: 0.765 -> 0.774 (real instruction count / cycles). Now 83.2% of core.sv's own throughput (up from 82.2%).
RAS accuracy:   11,455/11,456 CoreMark `ret` events correctly predicted (99.99%, essentially perfect for this workload's well-nested call/return pattern).
Fmax (FPGA):    not re-measured this round (per explicit priority on IPC over Fmax this session).
Notes: 8-entry x 32-bit stack, ID-stage speculative redirect (same mechanism as JAL/branch prediction), EX-stage verification against the real ALU-computed target, push/pop gated by already-bubble-safe EX-stage signals so wrong-path instructions can never corrupt the stack. 96.4% of CoreMark's real JALR events are the standard `ret` idiom (measured before implementing). Cumulative session progress: CoreMark/MHz 0.960073 -> 0.987515 (static predictor) -> 1.001362 (JAL redirect) -> 1.012981 (RAS), with two reverted dead ends (EX-stage branch resolution, dynamic 2-bit predictor) documented separately. Remaining overhead (mispredicted branches, correctly-predicted-taken branches' inherent 1-cycle cost, non-ret JALR) has no validated low-risk next step identified yet.

## Milestone: real FPGA + ASIC impact of this session's IPC work — 2026-10-22
Correctness:    unchanged (riscv-arch-test 39/44, CoreMark CRCs match on both cores).
FPGA (Vivado):  LUTs 2267 -> 1790 (-21%, real area win). Fmax ~71.53MHz -> ~65.41MHz (-8.6%, real regression -- new critical path through a wider flush condition now checking JALR/RAS-mispredict/branch-mispredict together). Net real-world metric CoreMark/sec: 68.67 -> 66.26 (**-3.5%**), despite CoreMark/MHz itself improving +5.5% (0.960073 -> 1.012981).
ASIC (OpenLane/sky130): core_pipelined's first-ever ASIC run. Needed USE_SRAM_DMEM added to core_pipelined.sv first (verified safe: dmem_sram.sv's timing contract is identical to dmem.sv's). core.sv closes cleanly at CLOCK_PERIOD=25 (40MHz); core_pipelined needs CLOCK_PERIOD=29 (~34.5MHz, +29% slower) for the same clean WNS=0/TNS=0 bar -- measured by sweeping 25ns (WNS=-1.664ns) -> 28ns (WNS=-0.164ns) -> 29ns (clean), not guessed.
ASIC comparison (same die area, same SRAM macro, both clean):
  Stdcell area: core.sv 54,399.7 um^2 -> core_pipelined 93,586 um^2 (+72%, real -- more pipeline registers/control logic).
  Macro area: 190,713 um^2 both (identical, confirms apples-to-apples methodology).
  Power total: core.sv 4.54mW -> core_pipelined 6.80mW (+50%).
  LVS: 0 errors both. Route/KLayout DRC: 0 both. Magic DRC: 2,832,096 both (identical, same known tool artifact).
  Antenna: core.sv 13 nets/14 pins/272 diodes -> core_pipelined 27 nets/33 pins/311 diodes (roughly doubled, same documented issue class, not new).
Notes: FPGA LUT count and ASIC stdcell area diverge in direction (pipelined core is smaller on FPGA, bigger on ASIC) -- FPGA flip-flops are "free" within a slice's existing LUT/FF fabric; ASIC synthesizes every one as its own standard cell, so a design with more pipeline registers costs more there even when its combinational logic shrank. Honest bottom line: this session's IPC work (static predictor, JAL redirect, RAS) is a real win on cycle count, and a real, now-measured cost on Fmax (both toolchains) and ASIC area/power. CoreMark/sec on FPGA is currently worse than before this work started. A dedicated Fmax-recovery pass (same playbook as round 2, not yet attempted for this architecture) is the open next step to determine whether this is a net win.

## Milestone: Fmax recovery pass (logic fix + retiming strategy) — 2026-10-23
Correctness:    unchanged (riscv-arch-test 39/44, CoreMark CRCs match, identical cycle counts throughout).
FPGA (Vivado):  WNS -5.284ns -> -4.838ns. Fmax ~65.41MHz -> ~67.39MHz (+3.0%). LUTs 1795 -> 1844 (+2.7%, normal retiming cost).
CoreMark/sec:   66.26 -> 68.27 -- within 0.6% of round 2's pre-regression baseline (68.67), while keeping this session's real IPC gains (CoreMark/MHz 1.012981, true IPC 0.774).
Notes: Two independent fixes. (1) Removed a provably redundant double-gate in RAS-verification logic (ras_mispredict_ex -> ras_target_mismatch_ex, boolean-algebra-verified equivalent) -- real but small on its own (WNS barely moved) since route delay now dominates the path. (2) Adopted a retiming-focused Vivado strategy (PerformanceOptimized synth + Explore placement + AddRetime + HigherDelayCost routing) for fpga_top_pipelined specifically, now the standard build in fpga/vivado_synth.tcl -- zero RTL risk (tool-verified functionally equivalent), and did most of the real recovery work. core.sv's own fpga_top build is unchanged; this strategy hasn't been measured there. ASIC (sky130) numbers not re-measured against either fix this round -- flagged as an open gap.

## Milestone: registered redirect — net win vs round 2, biggest single Fmax fix — 2026-10-23
Correctness:    riscv-arch-test 39/44 (same 5 expected Misalign failures, cycle counts correctly up slightly). CoreMark CRCs match, err=0.
FPGA (Vivado):  WNS -4.557ns -> -3.655ns. Fmax ~68.7MHz -> ~73.2MHz (biggest single Fmax win measured this project).
CoreMark/MHz:   1.012981 -> 0.962191 (honest cost: EX-resolved redirects now cost 3 bubble cycles instead of 2).
Net vs round 2 baseline (71.53MHz / 0.960073 CoreMark/MHz / 68.67 CoreMark/sec): Fmax +2.4%, CoreMark/sec +2.6% (70.46) -- the full branch-prediction/JAL-redirect/RAS/Fmax-recovery body of work is now a genuine net win on real FPGA hardware.
Notes: Registered the EX-resolved redirect (flush_d/pc_redirect_target_d) before pc_next uses it, breaking the combinational chain from a load's forwarded value (through the main ALU) to the PC register's own D-pin. A real bug (wrong-path register writes leaking through after a taken branch/JAL/JALR) was found and fixed before trusting any measurement: the wrong-path window extends from 2 to 3 instructions when the redirect itself is delayed, needing a third bubble term (flush_d2) while the bubble's first term stays the immediate, undelayed flush. Part of an ongoing push toward a 200MHz target (currently ~73.2MHz) -- see design-notes for the full cycle-by-cycle derivation.

## Milestone: load-use stall + free retiming wins — 200MHz push, round 1 — 2026-10-24
Correctness:    unchanged (riscv-arch-test 39/44, same 5 expected Misalign failures, identical cycle counts on every passing test). CoreMark CRCs match, err=0. New dedicated test (tb_core_pipelined_load_use_stall.sv) covers the two zero-gap hazard shapes nothing else did: store-after-load (address and data) and JALR-after-load.
FPGA (Vivado):  WNS -3.655ns -> -1.446ns. Fmax ~73.23MHz -> ~87.37MHz (+19.3% this round -- load-use stall plus four zero-RTL-risk synthesis-strategy wins (extra phys_opt retiming, synth_design -retiming, route_design AggressiveExplore) -- +22.1% over round 2's original 71.53MHz baseline). LUTs 1866 -> 1930 (+3.4%), Registers 1694 -> 1730 (+2.1%) -- normal cost of the stall's own control logic and the extra retiming. Critical path is now 83% route delay / 17% logic (11 levels, no carry chain) -- the ALU-depth problem is gone; further gains would need floorplanning (pblocks), not RTL or synthesis-directive changes -- not attempted this round (briefly scoped: low utilization suggests it's not congestion-limited, and BRAM column placement adds real risk to a blind attempt without visual tools).
CoreMark/MHz:   0.962191 -> 0.943445 (-2.0%, real IPC cost: 20,650 load_use_stall cycles out of 1,059,945 total, 1.95%).
CoreMark/sec (Fmax x CoreMark/MHz): 70.46 -> 82.43 (+17.0% -- the Fmax gain dominates the small IPC cost by a wide margin).
ASIC (OpenLane/sky130): re-measured at the same CLOCK_PERIOD=29 that closed cleanly before -- still closes cleanly (no setup/hold violations, LVS passes). A real DRC/antenna anomaly found and flagged (Magic DRC 2.8M errors vs KLayout DRC's 0 on the identical GDS, 53 antenna violations vs. the previously-documented 2) -- looks like a tool/rule-deck issue given the two independent checkers disagree this starkly on the same geometry, not investigated further this round.
Notes: The real fix is a targeted one-cycle load-use stall (core_pipelined.sv's first data-hazard stall, despite stage 3a's "forwarding replaces stalling entirely") -- removes the 0-cycle load-use MEM-stage forwarding bypass that carried dmem's own BRAM read latency combinationally into the PC register, dmem's own write-enable decode, and several ID/EX control registers' reset term, all at once. Three additional, independent, zero-RTL-risk synthesis-strategy wins (extra phys_opt_design retiming iterations, synth_design's own -retiming flag) added on top for free. Two experiments tried and reverted after real measurement showed a net regression despite sound logic (predict_redirect_id's raw-flush gating, a dedicated BEQ/BNE equality comparator) -- both are documented in design-notes.md as a real lesson about this FPGA's placement sensitivity, not silently dropped. A third avenue (moving branch/JALR misprediction detection to the MEM stage) was analyzed cycle-by-cycle and found to have a fundamental IPC-destroying flaw before any code was written -- also documented, not implemented. Still well short of the user's 200MHz floor; current critical path (u_core/rd_wb_reg -> u_core/ras_predict_ex_reg's reset pin) is the same general "ALU result -> flush -> wide reset-pin fanout" family, now structurally hard to shrink further without either accepting a bigger IPC cost or a properly-designed pipeline restructure (not attempted this round, given the risk of a rushed one).

## Milestone: FPGA 180MHz on the board clock; verified comparison against published cores — 2026-11-07
Correctness:    riscv-arch-test 39/44 (by design, see CLAUDE.md), identical cycle counts in both the ASIC and FPGA parameter sets; CoreMark CRCs match; new reset regression test (first instruction executed exactly once).
CoreMark/MHz:   **0.943** (core_pipelined, RV32I, no M extension, GCC -O2, ITERATIONS=1: 1,059,945 cycles; one iteration includes startup, so this slightly understates a ≥10s official run).
Fmax (FPGA):    **180MHz on the Arty A7-35T (xc7a35t, -1 speed grade)**: MMCM from the 100MHz board clock, post-route WNS +0.003ns / WHS +0.086ns. The best exploration build reached ~185MHz.
CoreMark/s:     **≈170** (0.943 × 180).
LUT / FF / BRAM: **1214 LUT, 527 FF, 8 BRAM tiles** for the whole CoreMark system: core, 16KB instruction memory, 16KB data memory, MMCM.
Fmax (ASIC):    sky130 hd: 200MHz typical (+0.078ns), ≈100MHz slow corner, hold clean at all corners (see design-notes).

### Published reference points (read from the projects' own READMEs, 2026-11-07)
| Core / config | ISA | CoreMark/MHz | DMIPS/MHz | Artix-7 Fmax | LUT / FF | Measured how |
|---|---|---|---|---|---|---|
| **This core** | RV32I | **0.943** | not measured | **180MHz (-1)** | 1214 / 527 (incl. memories) | full system, Vivado post-route, slowest speed grade |
| VexRiscv small and productive | RV32I | not published | 0.82 | 232MHz | 816 / 534 | CPU only, **fastest speed grade**, unattainable clock constraint |
| VexRiscv small (no bypass) | RV32I | not published | 0.52 | 240–243MHz | 504–556 / 505–566 | same |
| VexRiscv full no cache | RV32IM | 2.30 | 1.21 | 216MHz | 1418 / 949 | same |
| VexRiscv full (4KB I$/D$) | RV32IM | 2.30 | 1.21 | 199MHz | 1840 / 1158 | same |
| VexRiscv full max perf (8KB I$/D$) | RV32IM | 2.57 | 1.38 | 200MHz | 1935 / 1216 | same |
| PicoRV32 (regular) | RV32I(+opts) | **not published** | 0.516 (with fast MUL/DIV/barrel shifter; CPI ≈ 4.1) | no Artix-7 figure; 416MHz Kintex-7 -2 (`picorv32_axi`, TWO_CYCLE_ALU) | 917 / 583 (device unspecified) | Vivado 2017.3 |

Sources: https://github.com/SpinalHDL/VexRiscv, https://github.com/YosysHQ/picorv32 (README).

How to read it:
- **Speed grade:** VexRiscv's Artix-7 figures are on the fastest grade (-3); ours is on -1, typically ~20–25% slower silicon. They also synthesize the CPU alone, while ours includes the memories and the 16KB BRAM fetch path. Scaled to -1, the comparable RV32I VexRiscv configurations land in roughly the same ~175–190MHz range as ours (an estimate, not a measurement).
- **CoreMark:** no RV32I core in this table publishes CoreMark. The 2.30–2.57 VexRiscv numbers are RV32IM with a hardware multiplier, which CoreMark's matrix kernel uses heavily; ours does every multiply in software. A fair CoreMark comparison needs either the M extension here or an RV32I CoreMark run of a reference core.
- **CLAUDE.md's reference ladder needs correcting.** "PicoRV32 ~0.9" has no CoreMark source in PicoRV32's README, and "VexRiscv small/full ~1.4 / ~3.9" doesn't match VexRiscv's published 2.30–2.57 CoreMark/MHz (full RV32IM; none published for small). These were from memory and should be replaced with sourced figures.
- **Still to measure for a like-for-like table:** DMIPS/MHz (Dhrystone), and a ≥10s multi-iteration CoreMark run with the compiler version and flags recorded.

## Milestone: same-flow comparison against PicoRV32 — 2026-11-07
Everything identical except the CPU: this project's CoreMark image (RV32I, GCC -O2, ITERATIONS=1, same `coremark.{imem,dmem}.hex`), the same xc7a35t-1, the same 16KB instruction + 16KB data BRAM, the same Vivado script and strategy, and Fmax exploration targets (best of the targets tried). PicoRV32 is github.com/YosysHQ/picorv32 at ef203c2, configured RV32I (no MUL/DIV/compressed). It gets its look-ahead memory interface, so BRAM reads have zero wait states; it took exactly the same cycles as with an ideal zero-wait memory. Harness: `bench/refcores/` (`tb_coremark_picorv32*.sv`, `picorv32_bram_sys.sv`, `fpga_top_picorv32.sv`); build with `vivado_synth.tcl -tclargs fpga_top_picorv32[_bs] <period>`. CoreMark CRCs match on every core (identical work: 892,501 instructions).

| Core | Cycles | CPI | CoreMark/MHz | Best Fmax (targets) | **CoreMark/s** | LUT | FF | BRAM |
|---|---|---|---|---|---|---|---|---|
| **This core** (core_pipelined, FPGA config) | 1,059,945 | 1.19 | **0.943** | 185.3MHz (5.0ns; 178.8 @4.5) | **≈175** | 1266 | 556 | 8 |
| PicoRV32 default (two-stage shift) | 3,162,222 | 3.54 | 0.316 | 200.3MHz (3.5ns; 193.5 @4.5) | ≈63 | 1061 | 598 | 8 |
| PicoRV32 BARREL_SHIFTER=1 | 2,730,404 | 3.06 | 0.366 | 189.9MHz (4.5ns; 188.6 @3.5) | ≈70 | 1107 | 588 | 8 |

Reading it:
- **Throughput:** ~2.5–2.8× PicoRV32's CoreMark/s at similar size (+15–20% LUTs, −5–7% FFs), about 2.6–3× the work per clock at ~93% of its best clock.
- **Why:** a 5-stage pipeline with forwarding and branch prediction against PicoRV32's non-pipelined, multi-cycle design.
- **Not compared:** this says nothing about features (PicoRV32 has IRQs, counters, optional MUL/DIV/compressed, trap on misalignment; this core has none of these yet).
- **CLAUDE.md's "PicoRV32 ~0.9 CoreMark/MHz" is not supported:** measured on identical code it is 0.32–0.37.
- **Next reference:** VexRiscv, whose published figures are on the fastest speed grade, CPU-only.

### Same-flow comparison, continued: VexRiscv — 2026-11-07
VexRiscv (github.com/SpinalHDL/VexRiscv at baf7dc8, SpinalHDL 1.13.0), Verilog generated with its own `vexriscv.demo.GenSmallAndProductive` (RV32I, full bypassing, the closest like-for-like). Generation recipe: `nix shell nixpkgs#sbt nixpkgs#jdk17 -c bash -c 'sbt -java-home "<jdk17 home>" -batch "runMain vexriscv.demo.GenSmallAndProductive"'`. The `-java-home` matters: nixpkgs' sbt runs on Java 21, which VexRiscv's pinned sbt 1.6.0 cannot load.

VexRiscv's simple buses connect to the same two 16KB BRAMs (`bench/refcores/vexriscv_bram_sys.sv`): commands are always accepted and responses come from the registered BRAM read one cycle later, the timing those buses are designed for. Same CoreMark image, CRCs match, same xc7a35t-1, same Vivado script, best of three targets.

| Core | Cycles | CoreMark/MHz | Best Fmax (targets 4.0 / 4.5 / 5.0ns) | **CoreMark/s** | LUT | FF | BRAM tiles |
|---|---|---|---|---|---|---|---|
| **This core** | 1,059,945 | **0.943** | 185.3MHz | **≈175** | 1266 | 556 | 8 |
| VexRiscv SmallAndProductive | 1,590,158 | 0.629 | 169.0MHz (163.5 / 169.0 / 158.9) | ≈106 | 970 | 591 | 9 (regfile in 2 RAMB18) |
| PicoRV32 (barrel shifter) | 2,730,404 | 0.366 | 189.9MHz | ≈70 | 1107 | 588 | 8 |
| PicoRV32 (default) | 3,162,222 | 0.316 | 200.3MHz | ≈63 | 1061 | 598 | 8 |

Reading it:
- **Against VexRiscv's closest RV32I configuration:** ~1.5× its work per clock and ~10% higher Fmax, ≈1.65× its CoreMark/s, for ~30% more LUTs (1266 vs 970) and ~6% fewer FFs.
- **Cross-check of published figures:** VexRiscv's own 232MHz for this configuration is CPU-only on the fastest speed grade. On -1 with memories it reaches 169MHz, which is consistent with a ~25% speed-grade gap and supports the earlier estimate.
- **Pending:** VexRiscv's highest-performance uncached configuration (GenNoCacheNoMmuMaxPerf, dynamic branch prediction).

### Same-flow comparison, completed: VexRiscv NoCacheNoMmuMaxPerf — 2026-11-07
`vexriscv.demo.GenNoCacheNoMmuMaxPerf` is VexRiscv's highest-performance configuration without caches: dynamic branch prediction, single-cycle barrel shifter, hardware MUL/DIV, CSRs and a debug plugin (tied off via `VEX_HAS_DEBUG`). It runs the same RV32I CoreMark image (CRCs match), so its multiplier and divider are present in its area but never exercised. Same BRAMs, part, Vivado script; best of three targets.

**Final same-flow table** (identical binary, xc7a35t-1, 16KB+16KB BRAM, same Vivado script):

| Core | Cycles | CoreMark/MHz | Best Fmax | **CoreMark/s** | LUT | FF | BRAM | DSP |
|---|---|---|---|---|---|---|---|---|
| **This core** | 1,059,945 | 0.943 | **185.3MHz** | **≈175** | **1266** | **556** | 8 | 0 |
| VexRiscv NoCacheNoMmuMaxPerf | 1,017,094 | **0.983** | 155.0MHz (150.7 / 147.9 / 155.0 at 4.0 / 4.5 / 5.0ns) | ≈152 | 1682 | 1050 | 10 | 4 |
| VexRiscv SmallAndProductive | 1,590,158 | 0.629 | 169.0MHz | ≈106 | 970 | 591 | 9 | 0 |
| PicoRV32 (barrel shifter) | 2,730,404 | 0.366 | 189.9MHz | ≈70 | 1107 | 588 | 8 | 0 |
| PicoRV32 (default) | 3,162,222 | 0.316 | 200.3MHz | ≈63 | 1061 | 598 | 8 | 0 |

Reading it:
- **Against VexRiscv's best uncached configuration**, the strongest reference here: it does ~4% more work per clock (dynamic branch prediction against our static backward-taken + RAS). We clock ~20% higher, giving **≈1.15× its CoreMark/s with 25% fewer LUTs and about half the FFs**.
  - Its area includes MUL/DIV, CSRs and debug, which this core doesn't have and which RV32I CoreMark doesn't use, so part of the area gap is features.
- **Against the area-matched VexRiscv (SmallAndProductive):** ≈1.65× the CoreMark/s for ~30% more LUTs.
- **Against PicoRV32:** ≈2.5–2.8×.
- **IPC:** branch prediction is where VexRiscv MaxPerf wins per clock. A dynamic predictor is the obvious IPC lever if we ever want it.
- **Conclusion:** the pipeline is competitive with the best-known open-source RV32 core of this class on identical terms. The gaps are features (CSRs/traps/interrupts, M extension, debug), not microarchitecture quality.

## Milestone: ASIC signoff of the refactored core — 2026-11-09
Correctness:    unchanged and re-verified after the stage-module refactor: riscv-arch-test 39/44 (by design), CoreMark CRCs, Sail co-simulation (CoreMark, arch-test, 1,000 random programs) in both parameter sets.
Fmax (ASIC):    **guaranteed ≈95MHz** (10.5ns, setup met at the slow corner SS 100°C 1.60V, hold met at all corners); **typical 200MHz** target (TT, 5ns, within ±0.25ns placement noise). SRAM macro timing is TT-characterized only.
Signoff:        LVS clean; KLayout DRC 0; route DRC 0; Magic DRC 0 outside the SRAM macro (checked on GDS; all 2.83M reports are inside the OpenRAM macro); slew/cap/fanout 0 standard-cell violations vs library limits at TT/SS/FF; **3 antenna nets open** (1.07–1.77×).
Area:           0.61mm² die (780×780µm); 169.8k µm² standard cells (incl. 11,191 antenna diodes) + 190.7k µm² SRAM.
Power:          19.1mW (TT, 95MHz).
Notes:          OpenLane's own slew/cap targets (0.75ns / 0.2pF, half the library's 1.5ns) still show SS slew 1131 / cap 136, on register-file read-select nets; those are margins, not library violations. Full detail: design-notes 2026-11-08/09.

## Correction: real SRAM timing (SPICE characterization) — 2026-11-19
Supersedes the 2026-11-09 Fmax figures, which used the macro's analytical (estimated) TT liberty file.
SRAM (port 0, SPICE): min period TT 5.605ns / SS 14.375ns / FF 3.491ns; clk→dout TT 1.81–2.64ns (old file: 0.34–0.48ns).
Fmax (ASIC):    **≈46MHz guaranteed (SS)**, **≈95MHz typical (TT)**, ≈170MHz FF — committed signoff layout, real SRAM libs, OpenSTA period sweep. Limited at every corner by the half-cycle SRAM read path (dout0 → load format → wdata_wb), not by the core logic.
Notes:          The SRAM read path is now the top ASIC item (task #12). A full-cycle read would make the SRAM's own minimum period the limit: ≈178MHz TT / ≈70MHz SS, at the cost of a 2-cycle load-use penalty. Details: design-notes 2026-11-10 → 19.

## Milestone: SRAM read path fixed (LOAD_FMT_WB) — 2026-11-19
Correctness:    LOAD_FMT_WB=1 (ASIC): arch-test 39/44 (same set); Sail co-simulation CoreMark, arch-test and 1,000 random programs match; CoreMark exact CRCs. LOAD_FMT_WB=0 unchanged (arch-test identical to golden).
CoreMark/MHz:   **0.919** (ASIC config; 1,088,374 cycles; load-use penalty 2 cycles). FPGA config unchanged at 0.943.
Fmax (ASIC):    **≈178MHz typical (TT)**, **≈69.6MHz guaranteed (SS)**, ≥222MHz FF. Both TT and SS are set by the SRAM macro's own SPICE minimum period (5.605 / 14.375ns); the layout itself meets 5.6ns at TT and ≈11.3ns at SS. Was ≈95 / ≈46MHz.
CoreMark/s:     ≈164 typical, ≈64 guaranteed (was ≈90 / ≈43).
Signoff:        LVS clean, KLayout/route DRC 0, Magic DRC (GDS) 0 outside the SRAM macro, 0 standard-cell slew/cap/fanout violations vs library limits at all corners, hold met (FF +0.080). Open: 3 antenna nets (2.99×/1.71×/1.41×; lower diode thresholds reach 2 nets but cost ≈2% TT). SRAM-pin entries are the macro liberty's own self-inconsistent 0.5ns limit (waived).

## Milestone: M extension step 2 — hardware multiply (MUL/MULH/MULHSU/MULHU) — 2026-12-20
Correctness:    riscv-arch-test M multiply tests 4/4 PASS (RV32I set unchanged: 39/44 by design); Sail co-simulation of CoreMark rv32im and 300 multiply-heavy random programs match in all four configurations; rv32i CoreMark cycle-identical to before. Divide not implemented yet (CoreMark built -mno-div: library divide).
CoreMark/MHz:   **2.328** FPGA config (was 0.943), **2.140** ASIC config (was 0.919; the multiply's consumer waits 2 cycles there, like a load's).
Fmax (FPGA):    **160MHz** on the board (MMCM 8/5; was 180 for RV32I), WNS +0.002 / WHS +0.061ns. Limit: forwarded operand into the DSP multiplier inputs (≈164MHz).
Fmax (ASIC):    **≈177MHz typical (TT)**, 35ps short of the SRAM's 5.605ns; **≈69.6MHz guaranteed (SS), unchanged** (SRAM-limited, +3.32ns slack).
CoreMark/s:     FPGA ≈372 (was ≈170). ASIC ≈379 typical / ≈149 guaranteed (was ≈164 / ≈64).
Area:           FPGA 1,314 LUTs / 551 FFs / 4 DSP48 / 8 BRAM (was 1,214 / 527 / 0 / 8). ASIC die 860×860µm = 0.740mm² (was 0.608); standard cells 269,840µm² (was 176,912).
Signoff:        LVS clean; KLayout and route DRC 0; 2 antenna nets (was 3); 0 standard-cell slew/cap/fanout violations vs library limits at TT/SS/FF. Magic DRC: in-flow DEF view only (467 nwell.4 outside the macro, the known DEF-view artifact); GDS re-check not rerun.
Notes:          Details and the sequence of timing fixes: design-notes.md 2026-12-20, docs/m_extension_design.md ("as built").

## Milestone: M extension complete (divider) — FPGA runs the ASIC pipeline — 2026-12-20
Correctness:    riscv-arch-test M 8/8 + RV32I 39/44 (by design); Sail co-sim of full rv32im CoreMark (hardware divide) and 450 random programs in all four configurations; rv32i CoreMark cycle-identical.
CoreMark/MHz:   **2.141** (rv32im, hardware multiply and divide; both FPGA and ASIC builds now use LOAD_FMT_WB=1 and are cycle-identical).
Fmax (FPGA):    160MHz board build, WNS +0.007 / WHS +0.085.
Fmax (ASIC):    **≈165MHz typical (TT, layout-limited: multiplier operand fan-out)**; **≈69.6MHz guaranteed (SS, SRAM-limited, +2.62ns)**.
CoreMark/s:     FPGA ≈343. ASIC ≈353 typical / ≈149 guaranteed (RV32I baseline: ≈164 / ≈64).
Area:           FPGA 1,587 LUTs / 821 FFs / 4 DSP48 / 8 BRAM. ASIC die 900×900µm = 0.810mm²; standard cells 294,689µm².
Signoff:        LVS clean; KLayout/route DRC 0; 0 standard-cell slew violations; open: 8 antenna nets, 1 SS max-cap net, GDS-mode Magic DRC re-check.
Notes:          design-notes.md 2026-12-20 (step 3).

## Update: ASIC typical frequency restored; gate-level simulation — 2026-12-20
Fmax (ASIC):    **≈178MHz typical (TT, SRAM-limited again; layout +0.011ns at 5.605)**, **≈69.6MHz guaranteed (SS, SRAM-limited, +3.14ns)**. Layout runs/mext_bsel.
CoreMark/s:     ≈381 typical / ≈149 guaranteed (CoreMark/MHz 2.141).
Area:           die 900×900µm = 0.810mm²; standard cells 296,715µm².
Signoff:        LVS clean; KLayout/route DRC 0; Magic DRC (GDS) 0 outside the SRAM macro; 0 standard-cell slew/cap/fanout violations vs library limits at all corners; hold met. Open: 5 antenna nets (1.12–1.61× of 400).
Verification:   + gate-level simulation of the synthesized netlist in lockstep with the RTL (bench/gls): all 8 M ops incl. special cases, 0 mismatches.
Notes:          design-notes.md 2026-12-20 ("typical frequency back to the SRAM limit").

## Milestone: ASIC signoff clean (post-route antenna repair) — 2026-12-20
Fmax (ASIC):    ≈178MHz typical (TT), ≈69.6MHz guaranteed (SS); both SRAM-limited. Layout runs/mext_ant.
Signoff:        **LVS clean; KLayout DRC 0; route DRC 0; Magic DRC (GDS) 0 outside the SRAM macro; antenna 0; 0 standard-cell slew/cap/fanout violations vs library limits at TT/SS/FF; hold met at all corners.**
Area:           die 900×900µm = 0.810mm²; standard cells 296,727µm².
Notes:          RiscvCpu.DetailedRoutingAntennaRepair (asic/flow plugin). design-notes.md 2026-12-20 ("post-route antenna repair").

## Milestone: Caravel chip on ChipFoundry's SRAM, all checks clean — 2026-12-23
Layout:         asic/caravel_wrapper runs/c9: the RV32IM core with 16KB instruction + 64KB data memory (20 x CF_SRAM_1024x32) in Caravel's 2.92 x 3.52mm user area.
Correctness:    450/450 random programs match Sail; CoreMark over Wishbone 467,329 cycles in RTL and in the routed gate-level netlist; keyword spotting on the 16KB+64KB memories bit-exact (4 inferences, 37.4M cycles each, RTL simulation).
CoreMark/MHz:   2.140 (467,329 cycles for one iteration, core cycles from reset release to done).
Fmax (ASIC):    **125MHz typical (TT, limited by the SRAM's 8.0ns minimum)**, **71.5MHz guaranteed (SS)**. The earlier OpenRAM chip layout w4 was 133 / 66.7MHz with 28KB, but ChipFoundry rejects that macro.
CoreMark/s:     ≈267 typical / ≈153 guaranteed.
Area:           standard cells 0.494mm², SRAMs 2.380mm², in a 10.28mm² user area.
Signoff:        LVS, KLayout DRC, route DRC, antenna, power grid 0; hold met and 0 slew/load violations at TT/SS/FF; ChipFoundry precheck 14/14. Magic DRC reports only inside the vendor's SRAM (same as the macro alone).
Notes:          Antenna uses assumed SRAM gate areas (the vendor gives none). design-notes.md 2026-12-22.

## Milestone: ML accelerator (64 INT8 multipliers) and faster core, full-chip layout — 2026-12-28
Layout:         asic/caravel_wrapper runs/y3: RV32IM core, 16KB instruction + 48KB data memory (16 x CF_SRAM_1024x32) and the accelerator of docs/nn_accel.md, in Caravel's user area. An intermediate layout with 16 multipliers (j3) is described there too.
Keyword spotting: **82,564 cycles per inference** (mean of 60 inputs, 0 outputs wrong); 37.4M in software on c9. 1.15ms at 71.7MHz.
CoreMark/MHz:   **2.45** (407,601 cycles from reset release to done, -O2, as in the entries above; was 2.14): branch prediction at fetch, loads one cycle earlier. With -O3 2.63, was 2.29.
Clock (ASIC):   125MHz typical (TT, 1.80V, 25C: the SRAM's limit). Slow corner at 1.60V: **71.7MHz at -40C, 82.2MHz at 100C**. These include 5% on-chip variation, which c9's figures do not, and c9 was judged at 100C only, so they can't be compared with its 71.5MHz.
Energy:         **96µJ per inference** (typical, 1.80V, final wires and simulated activity); 80mW at 71.5MHz. 0.055 TOPS/W for the whole chip on this network (1 MAC = 2 operations).
Area:           logic 1.12mm², SRAMs 1.90mm².
Correctness:    220 random programs (three configurations) write the same registers and memory as the Sail-verified core of c9; riscv-arch-test 39/44 I (by design) and 8/8 M; accelerator against its model on 12,000 random operations; keyword spotting bit-exact in RTL and on the final gates.
Signoff:        LVS (fast_lvs), route DRC, antenna 0; hold met and 0 slew/load violations at SS (-40C, 100C), TT, FF; KLayout device layers 0; Magic 134 reports, all inside the vendor's SRAMs. ChipFoundry's precheck 15/15 (KLayout's metal rules and netgen LVS included).
Notes:          docs/nn_accel.md; docs/handoff_layout_flow.md; design-notes.md 2026-12-28.

## Update: accelerator 26% fewer cycles; FPGA build of the accelerator design — 2026-12-28
Keyword spotting: **60,855 cycles per inference** (mean of 60 inputs, 0 of 720 outputs wrong), was 82,564 with the same 64 multipliers. Multipliers at work 67% of the time, was 50%.
Area:           synthesis only, no layout yet: chip logic +11%, logic and SRAMs +3.4%. Speed per area at the same clock 1.31x.
Energy:         57.7µJ per inference before layout, was 62.1µJ by the same estimate (7% less; the laid-out version came to 96µJ with its real wires).
CoreMark/MHz:   2.45, unchanged (407,601 cycles).
FPGA (Arty A7-35T, `fpga_top_kws`, Yosys + nextpnr): **75MHz met** (reaches 78.9MHz), 12,009 LUTs / 6,791 FFs / 84 DSP48 / 16 BRAM. 0.81ms per inference. Not signed off in Vivado and not run on a board.
Correctness:    accelerator against its model on 4,044 random operations, and again as FPGA, clock-gated, fast and two-cycle-path variants; 90 random programs identical to the previous core; 45 with sleep; CoreMark over Wishbone.
Notes:          docs/nn_accel.md, fpga/README.md; design-notes.md 2026-12-28.

## Update: accelerator without pauses; idle power — 2026-12-29
Keyword spotting: **53,134 cycles per inference** (mean of 60 inputs, 0 of 720 outputs wrong), was 60,855. Multipliers at work 77% of the time, was 67%.
Area:           synthesis only, no layout yet: chip logic 0.930mm², was 0.927mm² (+0.3%). Speed per area at the same clock 1.15x; 1.50x against the laid-out y3.
Energy:         55.5µJ per inference before layout, was 57.7µJ by the same estimate.
Idle power:     **31mW at 100MHz with the core stopped** (y3's final layout, typical, user area only): the clock keeps running. 0.001mW leakage if it did not. With the clock gate added the same day: 20.9mW -> **0.21mW** (synthesized gates, before layout).
FPGA:           16,868 LUT cells before two small ones share a site (was 16,585), 6,869 FFs, same DSP blocks and block RAM; simulated, 0 wrong. **75MHz not met**: 62.8, 70.6 and 72.1MHz in three placements, over 80% of the paths wires.
Correctness:    accelerator against its model on 6,009 random operations (426 in the new mode), and again as FPGA, clock-gated, fast and two-cycle-path variants; keyword spotting on the synthesized gates and over Wishbone, 0 wrong. The core did not change.
Notes:          docs/nn_accel.md; design-notes.md 2026-12-29.

## Update: every block reviewed and slimmed — 2026-12-29
Before layout, same method as the update above. Keyword spotting: 53,134 cycles per inference, unchanged (60 inputs, 0 of 720 outputs wrong).
Area:           chip logic **0.891mm²**, was 0.931mm² (-4.3%). Alone: core multiplier -28%, requantizers -11% each.
Energy:         **52.7µJ** per inference, was 55.5µJ (-5%).
Idle power:     **0.15mW** at 100MHz with the clock stopped, was 0.21mW. It now also stops when the program has stored its halt word; the core used to spin at about 23mW until the firmware reacted.
Clock:          the core's paths are no longer among the slowest; the accelerator's remaining ones are at 10.0-10.2ns (100C, 1.60V, ideal wires). Real figures only after layout.
Divide:         37 cycles, was 36. CoreMark/MHz 2.45, unchanged (407,603 cycles).
Correctness:    riscv-arch-test 47 of 52 in the default and the chip's configuration (as before); 80 random programs with the same writes as the previous core, 30 more as FPGA; 32 with sleep, 8 of them with the real clock gates; accelerator against its model on 7 random sequences, also as FPGA, clock-gated and two-cycle-path variants; the clock switch at five pairs of clocks; keyword spotting on the synthesized gates, 0 wrong.

## Update: branch prediction looked up a cycle ahead — 2026-12-29
Before layout. The predictor's lookup was the slowest path of the first layout attempt.
Keyword spotting: **53,153 cycles per inference** (mean of 60 inputs, 0 of 720 outputs wrong), was 53,134.
CoreMark/MHz:   **2.44** (409,105 cycles), was 2.45.
Correctness:    riscv-arch-test 47 of 52 in both configurations (as before); 60 random programs with the same writes as the previous core, 20 of them as FPGA; 8 with sleep and the real clock gates; keyword spotting over Wishbone, 0 wrong.

## Milestone: final full-chip layout — 2026-12-30
Layout:         asic/caravel_wrapper runs/r11: RV32IM core, 16KB instruction + 48KB data memory (16 x CF_SRAM_1024x32) and the 64-multiplier accelerator in Caravel's user area.
Keyword spotting: **53,153 cycles per inference** (mean of 60 inputs, 0 of 720 outputs wrong), was 82,564 in the layout before (y3). 0.74ms at 72.0MHz, 0.43ms at 125MHz.
CoreMark/MHz:   2.44 (409,105 cycles, -O2).
Clock (ASIC):   125MHz typical (TT, 1.80V, 25C: the SRAM's limit). Slow corner at 1.60V: **72.0MHz at -40C, 83.5MHz at 100C** (y3: 71.7 and 82.2), with 5% on-chip variation.
Energy:         **99.2µJ per inference** (typical, 1.80V, final wires, simulated activity with glitches; added later the same day); 131mW at 71.5MHz. Without glitches, as in every entry above: 83.5µJ, was 96µJ; 110mW. 0.053 TOPS/W for the whole chip on this network.
Idle power:     **0.55mW** at 100MHz with the core stopped, was 31.0mW.
Area:           logic 1.19mm² (was 1.12mm²), SRAMs 1.90mm². Speed per area at the same clock 1.52x of y3's.
Correctness:    keyword spotting bit-exact on the final gates (3 power-up states; two altered netlists fail) and in a simulation of the whole Caravel chip (one input, 58,967 cycles); core and accelerator as in the two updates above.
Signoff:        LVS (fast_lvs), route DRC, antenna 0; hold met (+0.024ns) and 0 slew/load violations at SS (-40C, 100C), TT, FF; KLayout device layers 0; Magic 132 reports, all inside the vendor's SRAMs; supply drop 32mV on each rail at 185mW. ChipFoundry's precheck, run locally: 15 of 15 required checks pass (its optional Magic DRC skipped; Magic run separately, above).
Notes:          docs/nn_accel.md ("Final layout"); docs/handoff_layout_flow.md items 24-28; design-notes.md 2026-12-30.

## Update: partial sums in the accelerator — 2026-12-30
In the RTL after `r11`, not in a layout. Rows of more than 64 inputs run on the accelerator (docs/nn_accel.md, "Partial sums").
Keyword spotting: 53,153 cycles per inference (mean of 60 inputs, 0 of 720 outputs wrong), unchanged. Energy before layout, typical, 1.80V, without glitches: 53.0µJ (+0.5%), was 52.7µJ.
Anomaly detection: **5,000 cycles per input** (8 at a time, all outputs equal to TensorFlow Lite's), was 1,502,000 on the core. Loading weights over a 40MHz bus: 1.6ms per input.
Area:           accelerator 0.673mm² synthesized, was 0.665mm² (+1.2%).
Clock:          10.61ns before layout at 1.60V, 100C, was 10.58ns.
Correctness:    12,114 operations in 4,800 tests, all right; variants with clock gates, FPGA and slow-path check; 7 planted faults caught.

## Update: the other MLPerf Tiny networks, and loading from Caravel's flash — 2026-12-30
Simulated, RTL after `r11`. Computing only, at 125MHz (typical, 1.80V, 25C): image classification 692,704 cycles, 5.54ms; visual wake words 273,688 cycles, 2.19ms (added up from measured layers, `bench/nets/run.sh` and `nets.py`).
Loading over the whole Caravel chip at 40MHz: 1.07MB/s with today's firmware, 1.88MB/s at best (`bench/caravel/run_caravel_test.sh load`).

## Update: a gap between the accelerator's input rows — 2026-12-31
In the RTL after `r11`, not in a layout (docs/nn_accel.md). Image classification 367,832 cycles (was 692,704, from measured layers), 2.94ms at 125MHz (typical, 1.80V, 25C).
Keyword spotting: 53,153 cycles, unchanged, 0 of 720 outputs wrong. Accelerator 0.6735mm² synthesized (+0.05%); 10.66ns before layout at 1.60V, 100C (was 10.61ns).
Energy before layout, without glitches, typical, 1.80V: 53.0µJ, unchanged. Correctness: 11,929 random operations, all right.

## Update: visual wake words with 4KB + 64KB of memory — 2026-12-31
In the RTL after `r11` with `DATA_64K`, not in a layout. **254,753 cycles per image**, 2.04ms at 125MHz (typical, 1.80V, 25C), without writing the image (27.6KB). 60 photos, 0 of 120 outputs wrong.
Area:           one SRAM block more (17 instead of 16, +0.119mm²); logic 0.9020mm² synthesized, was 0.9017mm².
Clock:          10.76ns before layout at 1.60V, 100C, with both memories.
Energy before layout, typical, 1.80V, without glitches: visual wake words **173µJ per image**, keyword spotting 53.0µJ, unchanged.
Correctness:    riscv-arch-test 47 of 52, as before; 60 random programs with sleep; 1,000 random accelerator tests; anomaly detection, layer and clock-switch tests.

## Update: narrow layers without pauses — 2026-12-31
In the RTL after `r11`, not in a layout (docs/nn_accel.md, "Weights stay, pixels stream"). Visual wake words with `DATA_64K`: **162,800 cycles per image**, was 254,753; 1.30ms at 125MHz (typical, 1.80V, 25C). 60 photos, 0 of 120 outputs wrong.
Keyword spotting: 224,823 cycles for 4 inputs, was 225,179, with both memories; 0 wrong.
Area:           logic 0.9063mm² synthesized, was 0.9020mm² (+0.5%). Speed per area with memory, same clock: visual wake words 1.56x, keyword spotting 1.00x.
Clock:          10.76ns before layout at 1.60V, 100C, unchanged.
Energy before layout, typical, 1.80V, without glitches: visual wake words **137µJ per image** (139.4 and 135.5 for two photos), was 173µJ; keyword spotting 53.2µJ, was 53.0µJ.
Correctness:    4,800 random operation lists, and variants; a rare fault of the old design fixed (docs/nn_accel.md). Synthesized gates right for both networks.

## Update: visual wake words on the whole Caravel chip — 2026-12-31
Simulation, Caravel's RTL, RTL after `r11` with `DATA_64K`, all at 40MHz: one photo right, **19.5ms from image to answer**: 15.4ms writing the image from Caravel's flash, 4.1ms (162,800 cycles) computing.
Program and network: 25.3ms, once. Keyword spotting with the new firmware: one input, 0 wrong, 58,875 cycles.

## Milestone: final full-chip layout with 4KB + 64KB — 2027-01-01
Layout:         asic/caravel_wrapper runs/m9: RV32IM core, 4KB instruction + 64KB data memory (17 x CF_SRAM_1024x32), the 64-multiplier accelerator with partial sums, gap setting and narrow layers without pauses. Replaces `r11`.
Keyword spotting: **53,061 cycles per inference** (mean of 60 inputs, 0 of 720 outputs wrong), was 53,153. 0.70ms at 76.2MHz, 0.42ms at 125MHz.
Visual wake words: **162,800 cycles per image**, 1.30ms at 125MHz. `r11` can't run it.
Clock (ASIC):   125MHz typical (TT, 1.80V, 25C: the SRAM's limit). Slow corner at 1.60V: **76.2MHz at -40C, 86.2MHz at 100C** (r11: 72.0 and 83.5), with 5% on-chip variation.
Energy:         typical, 1.80V, 25C, final wires, with glitches: keyword spotting **93.7µJ** (r11: 99.2µJ), visual wake words **221µJ**. Without glitches 80.7µJ (83.5µJ) and 199µJ.
Power:          keyword spotting 124mW at 71.5MHz, 217mW at 125MHz; visual wake words 97 and 170mW.
Idle power:     **0.53mW** at 100MHz with the core stopped (r11: 0.55mW).
Area:           logic **1.14mm²** (r11: 1.19mm²), SRAMs 2.02mm² (1.90mm²), together +2%. 7,892 gates whose outputs nothing read (0.041mm²) are out.
Correctness:    both networks bit-exact on the final gates (3 power-up states; two altered netlists fail); core and accelerator as in the updates above.
Signoff:        LVS (fast_lvs, 460,027 cells), route DRC, antenna 0; hold met (+0.071ns) and 0 slew/load violations at SS (-40C, 100C), TT, FF; KLayout device layers 0; Magic 140 reports, all inside the vendor's SRAMs; 5,355 SRAM supply contacts right; supply drop 31mV on each rail at 190mW. ChipFoundry's precheck, run locally: 15 of 15 required checks pass (its optional Magic DRC skipped; Magic run separately, above).
Notes:          docs/nn_accel.md ("Final layout (`m9`)"); docs/handoff_layout_flow.md items 29-34; design-notes.md 2027-01-01.

## Update: accuracy on MLPerf Tiny's test sets — 2027-01-01
RTL simulation, the design in `m9`; no change to the hardware.
Keyword spotting: **90.10%** on MLPerf's 1,000 clips (minimum 90%), 91.62% on all 4,890 test clips. 0 of 58,680 outputs differ from TensorFlow Lite's.
Visual wake words: **84.8%** on MLPerf's list of 1,000 pictures (minimum 80%): no person 93.4%, person 76.2%. 0 outputs differ. The pictures were shrunk to 96x96 by us, not MLPerf's own files. 162,797 cycles each.
Cycles:         keyword spotting **53,880 per inference on real clips** (52,266 to 54,477), 1.5% more than the 53,061 on the 60 generated inputs used so far. 0.43ms at 125MHz (typical, 1.80V, 25C), 0.71ms at 76.2MHz (1.60V, -40C).

## Update: energy on real keyword clips — 2027-01-02
Final layout `m9`, its gates and extracted wires, with glitches, typical, 1.80V, 25C; no change to the hardware. `asic/power/clips.sh`.
Energy:         **89.7µJ per inference**, mean of 8 random clips of the 4,890 official ones (88.4 to 90.8µJ), outputs equal to TensorFlow Lite's. 4% below the 93.7µJ of the generated input used so far, which stays the figure to compare with earlier entries.
Sampling:       200 windows of 100 cycles, 37% of each run. With the usual 50 windows the mean is 89.8µJ, single clips up to 1.9% off; the generated input gives 94.0µJ instead of 93.7µJ.
