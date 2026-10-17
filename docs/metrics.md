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
