# The chip's user design on Caravel (2026-12-20)

What goes into Caravel's user area: the pipelined RV32IM core with loadable
SRAM memories, loaded, started and read back by Caravel's management core over
Wishbone. Decisions behind it: the 2026-12-20 discussion (workloads that fit
on-chip, no off-chip memory port, management-core loading, the core on
`user_clock2`), recorded in `docs/design-notes.md`.

## Blocks

```
 user_project_wrapper (Caravel's fixed ports)
 └─ riscv_soc
    ├─ Wishbone slave, CTRL/STATUS/CYCLES        (wb_clk_i)
    ├─ loader handshake, synchronizers           (both clocks)
    └─ core_pipelined  USE_SRAM_IMEM/DMEM        (user_clock2)
       ├─ imem: 16 x 2KB SRAM macros (32KB)   port 0 core fetch / loader, port 1 read-back
       └─ dmem: 32 x 2KB SRAM macros (64KB)   port 0 core load/store / loader, port 1 read-back
```

Source: `rtl/user_project_wrapper.sv`, `rtl/riscv_soc.sv`, `rtl/sram_banks.sv`,
`rtl/dmem_banked.sv`, `rtl/imem_pipelined.sv` (`USE_SRAM`), `rtl/core_pipelined.sv`.

## Memories

Macro: `sky130_sram_2kbyte_1rw1r_32x512_8` (OpenRAM; 683×417µm, 0.285mm²; the
largest complete pre-built sky130 OpenRAM macro: the 4KB/8KB/16KB entries in
the macro repository are configurations only, never generated). SPICE
characterization at TT/SS/FF: `asic/sram2k/char/` (the 1KB macro's method).

**Read timing.** The macro captures the address on the rising edge and drives
the data after the *falling* edge (its liberty times `dout` from it: ~1.8–2.6ns
at TT for the 1KB macro). No logic fits between `dout` and the next rising edge,
so `sram_banks`:
- registers every bank's `dout` raw, with a one-hot select of the bank that was
  read, aligned to those registers;
- selects the bank with an AND-OR *after* the registers;
- enables only the addressed bank (power).

The result is a registered-memory read, the same timing as the FPGA's block
RAM, so the pipeline is unchanged:
- **Instruction fetch** addresses the SRAM with `pc_d` (the PC's next value),
  exactly as the FPGA build's `IMEM_REG_OUT` does. CoreMark runs in the same
  number of cycles as with the FPGA's block RAM. Predecode moves after the
  bank multiplexer.
- **Data memory** gets the EX address at the EX/MEM edge, as before. Its raw
  word register is the one `LOAD_FMT_WB` already had (it formats loads in WB);
  that register now lives in the banks, one per bank, and the bank
  multiplexer runs in WB.

**Ports.** Port 0 (read/write, `clk0`) belongs to the core: it is the faster
port (port 1's `dout` is ≈0.15ns later). The loader writes through port 0 too,
while the core is held in reset. Port 1 (read-only, its own `clk1`) is the
management core's read-back, on the Wishbone clock.

**Sizes.** 32KB instruction memory and 64KB data memory: CoreMark (9.5KB of
code, ~9.6KB of data and stack) and MLPerf Tiny keyword spotting on the CPU
(~39KB of weights plus activations). Area: 48 macros ≈ 13.7mm², more than
Caravel's ≈10.3mm² user area. Accepted for now (decide at layout time).

## Wishbone map (offsets from `0x3000_0000`)

| Offset | Name | Access | Meaning |
|---|---|---|---|
| `0x0_0000` | CTRL | rw | bit 0 `run`: 0 holds the core in reset (loading allowed), 1 releases it |
| `0x0_0004` | STATUS | r | bit 0 run, bit 1 done, bit 2 fail |
| `0x0_0008` / `0x0_000C` | CYCLES | r | core cycles from reset release to done (frozen at done) |
| `0x1_0000`–`0x1_7FFF` | IMEM | rw | instruction memory; writes only while `run` = 0 |
| `0x2_0000`–`0x2_FFFF` | DMEM | rw | data memory; writes only while `run` = 0, reads any time |

Writes to memory while running, and to unmapped addresses, are acknowledged
and ignored.

**Done** uses the halt word every program here already stores (the
testbenches' convention, like riscv-tests' `tohost`): `0xC001C0DE` (pass) or
`0xBAADC0DE` (fail) to data-memory byte `0xFFF8`. The core's halt detector
compares registered copies of the EX store, so it adds no timing path. Done
also drives `mprj_io[16]` (an LED). The logic analyzer carries pc, retired,
halt, fail, run and the cycle counter.

## Clock-domain crossings

`wb_clk_i` (management, ~10–50MHz) and `user_clock2` (the core) are unrelated.

| Signal | Direction | How it crosses |
|---|---|---|
| `run` | bus → core | two-flop synchronizer |
| loader request (toggle) | bus → core | two-flop synchronizer; address/data held stable by the bus side until the acknowledge returns |
| loader acknowledge (toggle) | core → bus | two-flop synchronizer |
| done, fail | core → bus | two-flop synchronizer |
| `wb_rst_i` | bus → core | two-flop synchronizer (the core domain's own reset: without it the loader handshake could power up mismatched and write) |
| CYCLES | core → bus | read only after done: the counter is frozen, so no synchronizer |
| memory contents | either way | through the SRAM: written on one port, read on the other, never at the same time (loading only while the core is in reset; results read after done) |

After loading, the core stays in reset two more cycles with the loader
released, so the instruction SRAM reads address 0 before the first fetch,
as after any reset.

## Firmware

`sw/caravel_fw/run_program.c`, written with the management SoC's firmware APIs:
1. configures the UART and GPIO 16, and enables the Wishbone interface;
2. holds the core and writes the program image (`prog_image.h`, made from the
   program's hex images by `gen_image.py`), then checks a sample read back;
3. sets `run`, polls STATUS until done;
4. prints pass/fail, the cycle count and CoreMark's result words over the UART.

It compiles against `caravel_mgmt_soc_litex`. Simulating it on the full Caravel
model is stage 3 (Caravel's cocotb flow, which runs in Docker).

## Verification so far

- **CoreMark rv32im on the SRAM memories:** exact CRCs. Sail co-simulation
  matches with the program loaded through the loader ports: 245,889 register
  writes and 15,990 stores.
- **Random programs:** 300 with multiply/divide plus 150 RV32I, all match Sail.
- **Arch tests:** M 8/8 match Sail. RV32I: 32 match, plus the 5 by-design
  Misalign divergences (word-crossing accesses). The 7 exhaustive branch/jump
  tests (52–128KB) are skipped: they don't fit a 32KB instruction memory.
  They still run on the behavioral-memory configurations, whose fetch timing
  is identical.
- **`tb_soc`** (the whole user area, driven over Wishbone like the firmware):
  - loads CoreMark, reads it back, runs it to done;
  - reads the cycle count and the CRC words over the bus;
  - checks the done GPIO, and that a write while running is ignored;
  - passes at four clock ratios: core slower than the bus, equal, much faster
    (5.6ns core / 40ns bus), and with a 100ns bus.
  - The SRAM simulation model's arbitrary 3ns read delay had to become 1ns for
    periods under ~6ns; real timing is STA's job.
