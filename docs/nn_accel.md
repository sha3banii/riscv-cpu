# Neural-network accelerator (2026-12-25)

An INT8 accelerator for the chip's keyword-spotting network, on the data
memory's port. RTL, simulation, and a power estimate on synthesized sky130
cells: no layout yet.

## Result

MLPerf Tiny keyword spotting on the chip's configuration (16KB + 64KB SRAM
banks), RTL simulation, cycles from "input ready" to "12 outputs stored":

| | Cycles per inference | At 71.5MHz | At 125MHz | Speedup |
|---|---|---|---|---|
| CPU, existing code (`bench/kws/kws.c`, -O2) | 37,428,582 | 523ms | 299ms | 1 |
| CPU, same code at -O3 | 29,783,697 | 417ms | 238ms | 1.26 |
| CPU, hand-tuned inner loops (new) | 19,178,790 | 268ms | 153ms | 1.95 |
| **Accelerator** | **247,211** | **3.46ms** | **1.98ms** | **151** (78 against the tuned CPU code) |

- The times assume that the accelerator keeps `runs/c9`'s clock
  (71.5MHz guaranteed, 125MHz typical). **That is not shown yet.**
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

Where the 247,211 cycles go (first inference, rounded):

| Step | Cycles | Share |
|---|---|---|
| 4 pointwise convolutions | 164,400 | 67% |
| 4 depthwise convolutions | 42,700 | 17% |
| First convolution | 28,000 | 11% |
| CPU: lay out the input patches | 5,700 | 2% |
| CPU: softmax, store the result | 3,400 | 1% |
| Average pool, fully connected | 2,900 | 1% |

2.62M multiply-accumulates: 10.6 per cycle on average, out of 16.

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

## Size and speed (sky130 cells, before layout)

Yosys mapping to `sky130_fd_sc_hd`, with buffer and clock trees added by a
script (`asic/power/buffer.py`). No placement and only a crude wire model.

| | Standard cells |
|---|---|
| Chip logic without the accelerator | 0.189mm² |
| Chip logic with it | 0.487mm² |
| The accelerator alone | 0.310mm² (first version: 0.215mm²) |

A layout adds to this: `c9`'s standard cells are 0.494mm² for the logic that is
0.189mm² here. The accelerator has about 4,600 flip-flops, 2,048 of them the operand
buffer.

**Speed, the accelerator alone** (`asic/power/unit_sta.sh`, inputs arriving
2.5ns after the clock edge, buffered, crude wire model):

| | Slow corner | Typical | Cells |
|---|---|---|---|
| Before (247,211-cycle version, first form) | 15.4ns, 65MHz | 8.7ns | 0.270mm² |
| **Now** | **9.5ns, 105MHz** | **6.0ns, 166MHz** | **0.310mm²** |

`c9` guarantees 71.5MHz (14.0ns) and the newer, unpushed `c13` 86.3MHz
(11.6ns), so about 2ns is left for real wires. **A layout still has to confirm
it.** The change costs no cycles:

- Adders: Yosys and ABC turn a plain `+` into a ripple chain. `nn_add` is a
  Han-Carlson adder protected with `keep`. In a first try, `ks_adder` was
  no faster here and larger.
- Multipliers and sums: carry-save trees (`nn_csa`) with one adder at the end.
- Requantizer: four byte-wide products instead of two 16-bit ones, and "shift,
  then add 1 if it rounds up" instead of "add, then shift".
- Sequencer and writer: comparisons and next-line addresses a cycle early.

These adders suit the ASIC. On an FPGA they would not use the carry chains, so
the LUT count is higher than the 2,200 estimated for the first version.

## Power (estimate)

One keyword-spotting inference on the synthesized gates, typical corner (1.8V,
25C): 249,902 cycles, outputs correct.

| | Energy per inference | Share |
|---|---|---|
| Flip-flops | 85.0µJ | 37% |
| Program SRAM (the CPU polling, almost all of it) | 38.8µJ | 17% |
| Data SRAM | 36.5µJ | 16% |
| Logic gates | 34.4µJ | 15% |
| Clock tree | 31.5µJ | 14% |
| Idle SRAM | 1.6µJ | 1% |
| **Total** | **228µJ** | |

That is 65mW at 71.5MHz or 114mW at 125MHz while computing, 87pJ per
multiply-accumulate, 0.023 TOPS/W (one multiply-accumulate counted as 2
operations).

How: activity from 100 windows of 50 cycles spread over the inference, OpenSTA
for the cells, exact access counts times the vendor's energy per access for the
SRAMs. SRAM energy from the sampled windows agrees within 1% (77.5 / 76.8µJ).

What could move it:

- No layout: wires and clock tree are rough guesses, and real cell area is
  larger. Expect the cell part to rise.
- Glitches are not simulated (zero-delay gates), so the multipliers read low.
- The SRAM file gives 77.6pJ for each clock edge. This follows the format's
  definition, two edges per access (155pJ). If the vendor meant 77.6pJ per
  access, the total is 190µJ.
- Caravel's own circuits and the pads are not included.

CPU-only power was not measured.

To run (`asic/power/`): put the sky130 and CF_SRAM liberty files in
`build/power/`, then `synth.sh`, `buffer.sh`, `sim.sh accel 100 50`,
`power.sh accel` (`STA=` path to OpenSTA).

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
  was removed.
- **Adders and multipliers** against `+` and `*`: 200,000 cases each, 0 wrong.
- **Synthesized gates** (Yosys, generic) pass the same test: 143 operations.
  A whole keyword-spotting inference on the sky130 gates is also correct.
- **Whole user design over Wishbone** (`run.sh soc`), unrelated clocks:
  load, run, read back. Includes stopping the chip in the middle of an
  inference and starting again.
- **The core is undisturbed:** with ACCEL=0, the documented run is unchanged.
  With ACCEL=1 and the accelerator unused, the CPU-only program takes the same
  38,012,550 cycles (both checked on the first version; the core side has not
  changed since). The six `tb_core_pipelined_*` tests pass.
- **Not run:** Sail co-simulation and the arch tests (Sail is not installed
  here), and any layout.

## Run

    sim/run_nn_accel.sh                      # the accelerator alone
    bench/kws_accel/run.sh accel 60          # keyword spotting, 60 inputs
    bench/kws_accel/run.sh cpu | cpu_tuned   # the CPU versions
    bench/kws_accel/run.sh soc               # the whole user design

## Possible next steps

- **Clock gating:** flip-flops and clock tree are half the energy, and most
  flip-flops are clocked with nothing to store. The operand buffer's alone take
  25µJ, plus their share of the clock tree.
- **Sleep instead of polling:** the core spins for about 96% of the inference,
  which is most of the 38.8µJ of program SRAM energy plus the core's own logic.
- **Wider memory access** (two banks per cycle) is the way to a large further
  speed gain, since the single 32-bit port is now busy 95% of the time.
