# Working rules and decisions

What the project is, its flows, results and layout of folders: @README.md

This file holds only what the README doesn't: rules, constraints and
decisions. Put each fact in one of the two, not both.

## Working Model
Claude drives the work as the expert (decided 2026-12-20, replacing the
earlier "never write something I can't explain back" rule): design,
implementation, verification and physical design end to end, with every
result verified and documented (docs/design-notes.md, docs/metrics.md).
Decisions that change scope or direction still go to me first.

## Rules
- Aim for speed relative to area and energy, not raw speed bought with area.
- After every milestone, record clock speed, area, power and cycles in
  docs/metrics.md. Always give a clock speed with its corner (voltage and
  temperature).
- ChipFoundry's SRAM files (CF_SRAM_1024x32) are proprietary: never commit
  them, this repository is public.
- Nothing is submitted or sent to ChipFoundry without asking me.
- Before calling a layout final: timing at all corners, LVS, DRC, antennas,
  supply drop, gate simulation, and ChipFoundry's precheck.
- SystemVerilog only (not Verilog, HLS, Amaranth or Chisel).

## Dev Environment
- Windows host + WSL2 Ubuntu 24.04.4 LTS (Noble Numbat)
- Vivado: native Windows
- Everything else: WSL2
- Project lives at ~/projects/riscv-cpu (WSL2 native filesystem — NOT /mnt/c,
  for filesystem performance)
- JTAG/USB flashing: via usbipd-win passthrough, or Vivado Hardware Manager
  run natively on Windows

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
- riscv-arch-test, M extension: 8/8 PASS (47/52 with the base set below).
- riscv-arch-test, base set: 39/44 PASS, not 44/44 — by deliberate design
  decision (2026-10-18, see docs/design-notes.md), not a bug. The 5
  failures (Misalign-{lh,lhu,lw,sh,sw}-00) are exactly the cases where
  a misaligned access crosses a 4-byte word boundary; dmem.sv no
  longer supports that in hardware so it can map to real Block RAM
  (RISC-V's own spec permits this — Load/Store Address Misaligned
  exceptions exist precisely so an implementation can trap instead,
  same choice PicoRV32/SERV make). This core has no trap infrastructure
  yet, so the crossing case is not performed rather than trapped; it
  sets STATUS bit 3, and stops a simulation (2026-12-29). Within-a-word misalignment is still fully supported. **39/44
  is the actual, current bar for this gate** — not 44/44, and not a
  number expected to change without a scope decision (e.g. implementing
  the multi-cycle crossing-case split discussed and deferred on
  2026-10-18).

## Reference Cores
CoreMark/MHz measured here with one RV32I program (docs/metrics.md,
2026-11-07): VexRiscv small 0.629, max performance without caches 0.983;
PicoRV32 0.316, with barrel shifter 0.366. Our core had 0.943 on it at the
time; don't compare these with today's RV32IM figure.

## ChipFoundry
ChipFoundry (chipfoundry.io), checked 2026-11-21 on its own pages:
- $14,950 per project for 100 QFN parts and one Caravel evaluation board;
  the CF_SRAM macro adds a flat $2,500 per project at tapeout (noted 2026-12-22).
- $500 reservation (not refunded), 50% at the commit deadline (60 days before
  submission), the rest 14 days before.
- Shuttles, looked up 2027-01-01 through a web search, as their site is blocked
  from the cloud session; confirm before paying: CI2705 commit 2027-03-20, tapeout 2027-05-19,
  chips 2027-11-03; CI2709 commit 2027-07-24, tapeout 2027-09-22, chips
  2028-03-08. CI2612 is past. A February 2027 one is "planned", no dates found.
- Only the user area's GDS is submitted, checked with the precheck.

Alternatives looked at: Cadence's SKY130 MPW service and wafer.space
(GF180MCU, a different process). Details, packaging and bring-up:
docs/design-notes.md, 2026-10-15.

## Open and Decided
- Open, my decision: whether and when to submit to ChipFoundry.
- Workload: MLPerf Tiny (decided 2026-10-04). Keyword spotting is done;
  anomaly detection runs, limited by loading its weights
  (docs/comparison.md). Visual wake words needs 4KB program + 64KB data
  (`DATA_64K`, bench/vww), which the final layout `m9` has.
- Not planned unless decided: BF16, softmax in hardware, attention,
  RadioML as a demo.
