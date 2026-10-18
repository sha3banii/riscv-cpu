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
