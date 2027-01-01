# The chip's user design on Caravel (2026-12-20)

What goes into Caravel's user area: the pipelined RV32IM core with loadable
SRAM memories (16KB instruction, 64KB data), loaded, started and read back by Caravel's management core over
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
       ├─ imem:  4 x 4KB SRAM macros (16KB)  one port: core fetch, or the loader
       └─ dmem: 16 x 4KB SRAM macros (64KB)  one port: core load/store, or the loader
```

Source: `rtl/user_project_wrapper.sv`, `rtl/riscv_soc.sv`, `rtl/sram_banks.sv`,
`rtl/dmem_banked.sv`, `rtl/imem_pipelined.sv` (`USE_SRAM`), `rtl/core_pipelined.sv`.

## Memories

**16KB instruction + 64KB data memory: 4 + 16 ChipFoundry `CF_SRAM_1024x32`**
(4KB, single port, 388 × 307µm, 0.119mm²; 2.38mm² in all). Decided 2026-12-22:
ChipFoundry's precheck rejects the OpenRAM macros used before
(design-notes.md 2026-12-21). The macro costs a flat $2,500 per project at
tapeout. Its Verilog is not redistributable, so `asic/cf_sram/fetch.sh` downloads
it (git-ignored); the synthesis stub and the simulation model
(`sim/models/CF_SRAM_1024x32.v`) are ours, and `sim/run_vendor_sram_check.sh`
compares the model with the vendor's.

**Timing.** Minimum period 8.0ns at every corner (125MHz; OpenSTA doesn't check
it). Inputs are sampled on the rising edge, and the data follows the same edge by
2.5ns (TT) to 5.2ns (SS), so there is time for logic behind it. `sram_banks`:
- enables only the addressed bank (power);
- selects the bank (one-hot AND-OR) and then registers the word.

That is a registered-memory read, the same timing as the FPGA's block RAM, so
the pipeline and CoreMark's cycle count are unchanged:
- **Instruction fetch** addresses the SRAM with `pc_d`, the PC's next value.
  Predecode sits between the bank multiplexer and the instruction register.
- **Data memory** gets the EX address at the EX/MEM edge; its word register is
  the one `LOAD_FMT_WB` formats from in WB.

**One port.** It belongs to the core. While the core is held in reset, the
loader takes it to write and read words for the management core; the firmware
stops the core before reading results (done, fail and the cycle count survive).

**What fits:** CoreMark (9.3KB code, ~10KB data and stack) and MLPerf Tiny
keyword spotting (4.7KB code; 45.5KB of weights and buffers, plus stack).

**Floorplan** (`asic/caravel_wrapper/gen_placement.py`): all signal pins are on
the macro's bottom edge, so two bands of 10 macros face the core between them,
the instruction banks in the middle columns.

**Power** (`asic/caravel_wrapper/pdn_cfg.tcl`): the macro's supplies are metal-2
strips and it leaves metal 4 free, so the core's metal-4 straps run over it and
drop onto every strip they cross.

## Wishbone map (offsets from `0x3000_0000`)

| Offset | Name | Access | Meaning |
|---|---|---|---|
| `0x0_0000` | CTRL | rw | bit 0 `run`: 0 holds the core in reset (loading allowed), 1 releases it |
| `0x0_0004` | STATUS | r | bit 0 run, bit 1 done, bit 2 fail, bit 3 misaligned: a load or store crossed a word boundary, which the core does not perform (all but run held until the next run starts) |
| `0x0_0008` / `0x0_000C` | CYCLES | r | core cycles from run to done (frozen at done; kept when stopped) |
| `0x1_0000`–`0x1_3FFF` | IMEM | rw | instruction memory (16KB, or 4KB with `DATA_64K`, repeating through `0x1_FFFF`); only while `run` = 0 |
| `0x2_0000`–`0x2_FFFF` | DMEM | rw | data memory (64KB); only while `run` = 0 |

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
| done, fail | core → bus | two-flop synchronizer. After a start STATUS shows them only once the core side has confirmed the start (`started_q`), by when the last run's are cleared |
| `wb_rst_i` | bus → core | two-flop synchronizer (the core domain's own reset: without it the loader handshake could power up mismatched and write) |
| CYCLES | core → bus | read only after done: the counter is frozen, so no synchronizer |

**The core's clock stops when there is nothing to do** (2026-12-29): `run` = 0, no memory access from the bus waiting, no
reset. One clock gate (`soc_clkgate`) sits in front of everything on `user_clock2` except the synchronizers and its own
control, 11 flip-flops. It opens two or three cycles after a start or an access and closes 16 cycles after the
last reason to run. The firmware does nothing for it but clear `run`, as before. A program that has ended but was not stopped still
takes power. Tested by `sim/run_soc_clock.sh`: 1,500 random starts, stops, aborted runs and accesses at each of five
pairs of clocks, also with the library's clock gate (`GATE=1`).

**Fixed on the way:** if the firmware polled STATUS right after starting the core again, it could still see `done` of
the previous run, unless the core's clock was much faster than the bus. The old design had this too; the new
test found it.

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

**Flash clock:** `fast_flash.h` doubles the clock of Caravel's flash: a word takes 85 clocks instead of 149. It compares words read before and after the change
and goes back if they differ. `run_vww.c` runs visual wake words (4KB + 64KB). Loops that read long data from the flash belong in Caravel's RAM.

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
chip's present memories** (16KB + 64KB of CF_SRAM, 2026-12-22):
- `tb_soc` passes at 25/10ns and 40/5.6ns (bus/core): CoreMark to done in
  467,329 core cycles, the same as with every earlier memory;
- 300 random programs with multiply/divide and 150 RV32I: all match Sail;
- arch tests: 17 of 44 fit (12 match, 5 by-design Misalign divergences). On the
  behavioral memories, all 44: 39 match and the same 5 diverge;
- keyword spotting: 4 inferences, all 48 outputs equal to TFLite's;
- the SRAM model against ChipFoundry's own: 26,275 random reads and 27,309
  masked writes, no difference.

**With the accelerator, in the whole Caravel chip** (2026-12-28, `bench/caravel/run_caravel_test.sh kws`): Caravel's RTL,
its management core running our firmware, which loads the keyword-spotting program and network into our memories over
Wishbone, checks them, starts our core and prints the result over the UART. **One input classified, 0 outputs
wrong, 66,664 core cycles from start to end (the program's own start included), exactly as on our design alone.** Rerun 2026-12-29 with
the corrected test script: PASS, same numbers. **Four inputs: 0 outputs wrong, 256,004 cycles**, also exactly as on our
design alone. That run is marked FAIL in its own log: it had started with the older script, which stopped on the unused
result words after the first two (uninitialised memory). Its printed result was checked by hand; it was not run again.
**Again on 2026-12-29 with the faster accelerator and the clock switch: PASS, one input, 0 outputs wrong, 58,945 cycles**, again as on our
design alone (`docs/nn_accel.md`, "Idle power", on a hang in the simulation before that). `soc_smoke` passes too.
**2026-12-30, on the design of the final layout (RTL): PASS, one input, 0 outputs wrong, 58,967 cycles**, as on our design alone;
`soc_smoke` passes.
RTL, no delays, with the accelerator's and the core's adders and multipliers in plain form (`NN_FAST_SIM`); the unit test
compares both forms of the accelerator with the same model. Without that, Icarus Verilog evaluates the prefix trees path by path and one
clock cycle takes minutes: the first run seemed to hang for two hours. It is the simulator, not a loop in the
design: Yosys finds no combinational loops in the synthesized gates, which also run the program correctly.
`soc_smoke`, on the design without the accelerator, passes on the present RTL.

Without Docker: `NATIVE=1` uses Icarus Verilog 12 on this machine (settings at the top of the script).

**The whole chip with its final gates** (2027-01-01, `GL=1 NETLIST=<final netlist> bench/caravel/run_caravel_test.sh gates`): the layout's netlist of our
part and Caravel's own netlists, management core included. **PASS:** `soc_smoke`, loaded from flash by Caravel's core, all six results right, 452 cycles; keyword
spotting, one input, **0 outputs wrong, 58,875 cycles. Both the same as the source in the same test.** 1 hour 45 minutes. No wire delays: timing is checked by OpenSTA. Keyword spotting's program is put
into the SRAM models directly; loading it over the bus is covered by the RTL runs above. Our flip-flops start with random values (`docs/design-notes.md`).
