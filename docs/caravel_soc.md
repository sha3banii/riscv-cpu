# The chip's user design on Caravel (2026-12-20)

What goes into Caravel's user area: the pipelined RV32IM core with loadable
SRAM memories (12KB instruction, 16KB data), loaded, started and read back by Caravel's management core over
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
       ├─ imem:  6 x 2KB SRAM macros (12KB)   port 0: core fetch, or the loader
       └─ dmem:  8 x 2KB SRAM macros (16KB)   port 0: core load/store, or the loader
```

Source: `rtl/user_project_wrapper.sv`, `rtl/riscv_soc.sv`, `rtl/sram_banks.sv`,
`rtl/dmem_banked.sv`, `rtl/imem_pipelined.sv` (`USE_SRAM`), `rtl/core_pipelined.sv`.

## Memories

Macro: `sky130_sram_2kbyte_1rw1r_32x512_8` (OpenRAM; 683×417µm, 0.285mm²; the
largest complete pre-built sky130 OpenRAM macro: the 4KB/8KB/16KB entries in
the macro repository are configurations only, never generated). SPICE
characterization at TT/SS/FF: `asic/sram2k/char/` (the 1KB macro's method),
finished 2026-12-21; liberties in `asic/sram2k/macro/*.spice.lib`:

| Corner | Minimum period | Clock to `dout` (fastest–slowest entry) | 1KB macro, same corner |
|---|---|---|---|
| TT 1.8V 25°C | **5.752ns (≈174MHz)** | 1.95–2.69ns | 5.605ns |
| SS 1.6V 100°C | **15.0ns (≈66.7MHz)** | 3.26–5.10ns | 14.375ns |
| FF 1.95V −40°C | 3.54ns | 1.30–1.65ns | 3.491ns |

So the 2KB macro is ≈3–4% slower than the 1KB macro: the chip's
SRAM-limited frequencies become ≈174MHz typical and ≈66.7MHz guaranteed
(were ≈178 / ≈69.6). The vendor liberty that ships with the macro claims a
1.956ns period and 0.38ns clock-to-out at TT; a layout built against it
(`runs/cv1`) left the SRAM outputs unbuffered (see design-notes.md
2026-12-21). The flow uses the SS SPICE liberty, as on the 1KB layouts.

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

**Ports.** Only port 0 (read/write) is used. It belongs to the core, and it is
the faster port (port 1's `dout` is ≈0.15ns later). While the core is held in
reset, the loader takes it to write and read words for the management core.
Port 1 is tied off.

A first version gave the management core its own read-back on port 1, on the
bus clock. That sent all 48 macros' second outputs (1,536 wires) to a central
multiplexer, and the first full layout congested in global routing
(2026-12-21). Reading through the loader instead removes that multiplexer and
leaves one crossing mechanism. The cost is that the firmware stops the core
before reading results; done, fail and the cycle count survive that.

**Sizes: 12KB instruction + 16KB data memory, 14 macros (≈4.0mm²).**
- The macro blocks metal 1–4, so no wire can cross it: every signal routes
  through the channels between macros. In Caravel's 2.92 × 3.52mm user area
  that allows about 3 columns of at most 6–7 macros, plus the core's channel:
  realistically 14–18 macros.
- A first plan of 32KB + 64KB (48 macros) congested in global routing even on
  a 6.1 × 3.9mm die (2026-12-21).
- So the chip is **CoreMark-capable**: 9.3KB of code; ~10KB of data and
  stack.
- The data memory repeats every 16KB, so every program here runs unchanged:
  CoreMark's halt/report words at `0xFFF8`/`0xFFC0`, and the random
  programs' and arch tests' data regions, land in distinct places modulo 16KB.
- **Keyword spotting does not fit** (~45KB of data, 24KB of it weights). It
  stays a simulation result on the 64KB configuration (`bench/kws`).

**Floorplan** (`asic/core_sram/macro_placement.cfg`):
- left column: the 6 instruction-memory macros, mirrored so their
  address/control pins face the core;
- a ~650µm channel for the core;
- two columns of 4 data-memory macros;
- 80µm row channels, because each macro's 72 data pins are on its bottom edge.

## Wishbone map (offsets from `0x3000_0000`)

| Offset | Name | Access | Meaning |
|---|---|---|---|
| `0x0_0000` | CTRL | rw | bit 0 `run`: 0 holds the core in reset (loading allowed), 1 releases it |
| `0x0_0004` | STATUS | r | bit 0 run, bit 1 done, bit 2 fail (done/fail held until the next run starts) |
| `0x0_0008` / `0x0_000C` | CYCLES | r | core cycles from run to done (frozen at done; kept when stopped) |
| `0x1_0000`–`0x1_2FFF` | IMEM | rw | instruction memory (12KB); only while `run` = 0 |
| `0x2_0000`–`0x2_3FFF` | DMEM | rw | data memory (16KB, repeating through `0x2_FFFF`); only while `run` = 0 |

While running, memory writes are acknowledged and ignored and memory reads
return 0, as do unmapped reads.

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
| memory-access request (toggle) | bus → core | two-flop synchronizer; address, write data and read/write held stable by the bus side until the acknowledge returns |
| memory-access acknowledge (toggle) | core → bus | two-flop synchronizer; a read's data is captured in the core domain and held before the acknowledge toggles |
| done, fail | core → bus | two-flop synchronizer |
| `wb_rst_i` | bus → core | two-flop synchronizer (the core domain's own reset: without it the loader handshake could power up mismatched and write) |
| CYCLES | core → bus | read only after done: the counter is frozen, so no synchronizer |

After loading, the core stays in reset two more cycles with the loader
released, so the instruction SRAM reads address 0 before the first fetch,
as after any reset.

## Firmware

`sw/caravel_fw/run_program.c`, written with the management SoC's firmware APIs:
1. configures the UART and GPIO 16, and enables the Wishbone interface;
2. holds the core and writes the program image (`prog_image.h`, made from the
   program's hex images by `gen_image.py`), then checks a sample read back;
3. sets `run`, polls STATUS until done;
4. clears `run` (stops the core; done and the count are kept), then prints
   pass/fail, the cycle count and CoreMark's result words over the UART.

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
  - checks the done GPIO, that a write while running is ignored and a read
    while running returns 0, and STATUS after the core is stopped;
  - passes at four clock ratios: core slower than the bus, equal, much faster
    (5.6ns core / 40ns bus), and with a 100ns bus.
  - The SRAM simulation model's arbitrary 3ns read delay had to become 1ns for
    periods under ~6ns; real timing is STA's job.

The list above was run on the first, 32KB + 64KB configuration. **On the
chip's 12KB + 16KB configuration** (2026-12-21):
- `tb_soc` passes at 25/10ns and 40/5.6ns (bus/core): CoreMark to done in
  467,329 core cycles;
- Sail co-simulation of CoreMark: 245,925 register writes and 16,022 stores
  match exactly;
- 300 random programs with multiply/divide and 150 RV32I, regenerated to fit
  12KB: all match Sail;
- arch tests: almost all are 22–39KB, so only 6 RV32I tests fit; 3 match and
  3 are the by-design Misalign divergences. The rest keep their coverage on the
  larger configuration: the RTL differs only in the bank count, which
  CoreMark, the random programs and `tb_soc` exercise here.
