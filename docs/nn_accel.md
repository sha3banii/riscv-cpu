# Neural-network accelerator (2026-12-25)

An INT8 accelerator for the chip's keyword-spotting network, on the data
memory's port. RTL, simulation, a sky130 layout of the accelerator alone, and
a power estimate. The chip with the accelerator has not been laid out.

## Result

MLPerf Tiny keyword spotting on the chip's configuration (16KB + 64KB SRAM
banks), RTL simulation, cycles from "input ready" to "12 outputs stored":

| | Cycles per inference | At 71.5MHz | At 125MHz | Speedup |
|---|---|---|---|---|
| CPU, existing code (`bench/kws/kws.c`, -O2) | 37,428,582 | 523ms | 299ms | 1 |
| CPU, same code at -O3 | 29,783,697 | 417ms | 238ms | 1.26 |
| CPU, hand-tuned inner loops (new) | 19,178,790 | 268ms | 153ms | 1.95 |
| **Accelerator** | **249,011** | **3.48ms** | **1.99ms** | **150** (77 against the tuned CPU code) |

- The times assume that the accelerator keeps `runs/c9`'s clock
  (71.5MHz guaranteed, 125MHz typical, the SRAMs' limit). The accelerator's
  own layout reaches 98.8MHz guaranteed; the whole chip is not shown yet.
- The unpushed PC version (`c13`, with 4-way INT8 dot-product instructions)
  takes 1,510,685 cycles, from that session's records: the accelerator needs
  **6.1 times fewer**.
- Outputs are bit-exact: 60 inferences, all 720 outputs as expected. Four of
  the inputs are TFLite's own vectors; the rest are synthetic (noise, smooth,
  low-contrast and flat inputs), with expected values from `kws.c`, which
  matches TFLite. So the published accuracy (90.10% / 91.62%) carries over. The
  4,890 real clips were not rerun through the accelerator.
- The first row is the documented run, reproduced here to the cycle
  (149,714,328 for four). The new harness gives 38,012,550 for the same code.

Where the cycles go (first inference of the 247,211-cycle version, rounded; the
timing changes since then add 1,800 cycles, spread over the operations):

| Step | Cycles | Share |
|---|---|---|
| 4 pointwise convolutions | 164,400 | 67% |
| 4 depthwise convolutions | 42,700 | 17% |
| First convolution | 28,000 | 11% |
| CPU: lay out the input patches | 5,700 | 2% |
| CPU: softmax, store the result | 3,400 | 1% |
| Average pool, fully connected | 2,900 | 1% |

2.62M multiply-accumulates: 10.5 per cycle on average, out of 16.

The first version took 282,611 cycles. It computed one depthwise output pixel
at a time, using 4 of the 16 multipliers.

## How it works

```
 core (EX) ──────────────┐
                         ├─ dmem_banked (64KB, one 32-bit port)
 loader ──┐              │
          ├─ second leg ─┘   used when the core makes no access
 nn_accel ┘
   sequencer ─ 256-byte operand buffer ─ 4x4 multipliers ─ 16 accumulators ─ requantize
```

Files: `rtl/nn_accel.sv` (the accelerator; its header defines the descriptor
and weight-stream formats), `rtl/nn_accel_port.sv` (the port sharing).

- **It uses the existing data memory,** so it adds no SRAM. The core always
  has priority and never waits.
- **No logic is added to the core's address and data paths.** `dmem_banked`
  already had a second multiplexer leg for the loader, idle while the core
  runs. Only that multiplexer's select changes, from a static signal to one
  derived from two ID/EX register bits. It still needs checking in layout.
- **Two operations:**
  - *Matrix multiply:* 4 output pixels at a time; each weight word goes to all
    four, so one memory word per cycle feeds 16 multipliers. It covers
    pointwise, fully connected, and the first convolution once the CPU has laid
    out its patches.
  - *Depthwise:* 4 channels of 4 vertically adjacent output pixels at a time.
    Each input word serves every one of those pixels whose window covers it, so
    up to 12 multipliers are busy with a 3x3 kernel. It also does the average
    pool.
- **Requantization** is TFLite's, both rounding variants, one result per cycle.
- **It runs the whole network from one store.** The program writes
  `0xACCE0000 | descriptor address` to data address `0xFFBC` and polls that word
  until it reads 0. The accelerator reads its 11 descriptors itself.

Limits: depthwise needs stride 1 and an input zero point of -128 (any layer
after a ReLU); output channels must be a multiple of 4; at most 64 inputs per
output (matrix multiply).

## Turning it on

`ACCEL` in `core_pipelined` and `riscv_soc`, **default 0: the chip is as
before**. The memory macros keep their hierarchical names, so the existing
placement file fits either way. For the chip: set `ACCEL` on `riscv_soc` in
`user_project_wrapper.sv`, and add both new files to `VERILOG_FILES` in
`asic/caravel_wrapper/config.json`.

## Layout of the accelerator alone (sky130)

`asic/nn_accel/`: OpenLane 2.3.10, target 10.5ns (met), clock gates included
(`NN_CLKGATE`). The pins are timed against assumptions about the rest of the
chip (`nn_accel.sdc`).

| | 1st layout | 2nd | 3rd | **4th (final)** |
|---|---|---|---|---|
| Guaranteed (slow corner) | 14.0ns, 71.6MHz | 11.9ns, 84.2MHz | 11.26ns, 88.8MHz | **10.12ns, 98.8MHz** |
| Typical | 8.8ns | 8.5ns | 8.1ns, 123MHz | **8.1ns, 124MHz** (between registers: 5.3ns) |
| Cells | 0.482mm² | 0.429mm² | 0.426mm² | **0.449mm²** |
| Block | 0.824mm² | 0.840mm² | 0.836mm² | **0.836mm²** |
| Routing / antenna violations | 0 / 0 | 0 / 0 | 0 / 0 | **0 / 0** |
| Pins over the 0.75ns slew limit, slow corner | | | 291 | **0** |
| DRC (Magic, KLayout), LVS | clean | not run | clean | **clean** |
| Hold between registers | met | missed by 0.07ns | met | **met at all corners** |

For comparison: `c9` guarantees 71.5MHz, the unpushed `c13` 86.3MHz. The
accelerator would not limit either.

The 4th layout has the same RTL as the 3rd. The difference is `LAYERS_RC` in
`run.sh`: OpenROAD by default assumes half the real wire load and stops
repairing too early (`docs/handoff_layout_flow.md`).

Open points:

- Hold at five output pins (`mem_addr_o`, `mem_wdata_o`) misses by up to 0.015ns
  in the fast corner. It depends on the assumed clock delay outside the block.
- That and the timing at the pins need the whole-chip layout.

What the layouts led to:

- One signal (`c_dw`, depthwise or not) took 7ns through a chain of buffers.
  It and the requantizer's operands now have local copies (`nn_keep`).
- The memory word and the finished output byte are registered, and the check
  whether the next set may start is worked out a cycle early. Together 0.7% more
  cycles.
- Earlier, before layout: carry-save trees and Han-Carlson adders (`nn_add`,
  since Yosys and ABC turn a plain `+` into a ripple chain), and comparisons a
  cycle early.

These adders suit the ASIC. On an FPGA they would not use the carry chains, so
the LUT count is higher than the 2,200 estimated for the first version.

**Before layout**, core (`c9`), memories and the final accelerator together
(`asic/power/soc_sta.sh`, crude wire model that is several ns too fast): in the
slow corner the core's slowest path is 10.7ns, the accelerator's 7.9ns, so the
core sets the clock. Chip logic is 0.480mm² in this estimate; an earlier one had
0.190mm² without the accelerator and 0.457mm² with it.

## Clock gating

With `NN_CLKGATE` defined, the control logic's clock stops while there is
nothing to do, and each group of data registers is clocked only when it stores.
158 clock gates (`sky130_fd_sc_hd__dlclkp_2`). Without the define the registers
have enables and behave the same, for simulation and FPGA. When first added:
228µJ down to 172µJ per inference (whole chip), and 0.310mm² down to 0.273mm².

## Power

**The accelerator alone, from the final layout** (`asic/nn_accel/power.sh`:
extracted wires, typical corner, 1.8V, 25C):

| | At 100MHz | Per cycle |
|---|---|---|
| Running keyword spotting | 35.7mW | 357pJ (90µJ per inference) |
| Idle, the core running | 1.9mW | 19pJ |

Idle power is 83% clock tree. The 3rd layout took 33.7mW and 1.8mW.

**The whole user design, before layout** (`asic/power/`, crude wires): one
inference, 251,702 cycles, outputs correct.

| | Energy per inference | Share |
|---|---|---|
| Flip-flops | 44.8µJ | 26% |
| Program SRAM (the CPU polling, almost all of it) | 39.0µJ | 22% |
| Data SRAM | 36.5µJ | 21% |
| Logic gates | 32.4µJ | 19% |
| Clock tree | 20.1µJ | 12% |
| Idle SRAM | 1.6µJ | 1% |
| **Total** | **174µJ** | |

That is 50mW at 71.5MHz or 87mW at 125MHz while computing, 67pJ per
multiply-accumulate, 0.030 TOPS/W (one multiply-accumulate counted as 2
operations).

How: activity from 100 windows of 50 cycles spread over the inference, OpenSTA
for the cells, exact access counts times the vendor's energy per access for the
SRAMs. SRAM energy from the sampled windows agrees within 1%.

What could move it:

- The whole-design figure has no real wires; expect its cell part to rise.
- Glitches are not simulated in either (zero-delay gates), so both read low.
- The SRAM file gives 77.6pJ for each clock edge. This follows the format's
  definition, two edges per access (155pJ). If the vendor meant 77.6pJ per
  access, the total is 136µJ.
- About a sixth of the pins in the whole-design run have no recorded activity and
  OpenSTA derives it. With 40% missing the total changed by 0.4%.
- Caravel's own circuits and the pads are not included.

To run: put the sky130 and CF_SRAM liberty files in `build/power/`, then
`synth.sh`, `buffer.sh`, `sim.sh accel 100 50`, `power.sh accel` (`STA=` path to
OpenSTA). Layout: `PDK_ROOT=... asic/nn_accel/run.sh --run-tag x`, then
`asic/nn_accel/power.sh asic/nn_accel/runs/x`.

## Verification

- **Random operations against a reference model** (`sim/run_nn_accel.sh`):
  - about 3,700 random operations per seed, 4 seeds: shapes, strides, zero
    points, shifts 0–15, rounding ties;
  - a random "core" competes for the port, and its loads are checked;
  - all 64KB of memory are compared after every test, which also catches stray
    writes.
- **It found one bug,** fixed: single rounding with shift 0 did not round.
  Keyword spotting never uses that combination.
- **Planted bugs:** in the depthwise and requantize logic 8 of 8 found; after the
  timing changes 9 of 10. The tenth showed that some logic was not needed; it
  was removed. Clock gating 4 of 4, the changes after the layouts 6 of 6.
- **Adders and multipliers** against `+` and `*`: 200,000 cases each, 0 wrong.
- **Synthesized gates** (Yosys, generic, clock gates included) pass the same
  test: 274 operations. A whole keyword-spotting inference is also correct on
  the chip's sky130 gates and on the accelerator's netlist after layout.
- **Whole user design over Wishbone** (`run.sh soc`), unrelated clocks:
  load, run, read back. Includes stopping the chip in the middle of an
  inference and starting again.
- **The core is undisturbed:** with ACCEL=0, the documented run is unchanged.
  With ACCEL=1 and the accelerator unused, the CPU-only program takes the same
  38,012,550 cycles (both checked on the first version; the core side has not
  changed since). The six `tb_core_pipelined_*` tests pass.
- **Not run:** Sail co-simulation and the arch tests (Sail is not installed
  here), and a layout of the chip with the accelerator.

## Run

    sim/run_nn_accel.sh                      # the accelerator alone
    bench/kws_accel/run.sh accel 60          # keyword spotting, 60 inputs
    bench/kws_accel/run.sh cpu | cpu_tuned   # the CPU versions
    bench/kws_accel/run.sh soc               # the whole user design

## Possible next steps

- **Whole-chip layout** with `ACCEL=1`, on the newest core.
- **Sleep instead of polling:** the core spins for about 96% of the inference,
  which is most of the 39.0µJ of program SRAM energy plus the core's own logic.
- **Wider memory access** (two banks per cycle) is the way to a large further
  speed gain, since the single 32-bit port is now busy 95% of the time.
