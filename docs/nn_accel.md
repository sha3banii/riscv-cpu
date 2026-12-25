# Neural-network accelerator (2026-12-25)

An INT8 accelerator for the chip's keyword-spotting network, on the data
memory's port. RTL and simulation only: no layout, no timing analysis yet.

## Result

MLPerf Tiny keyword spotting on the chip's configuration (16KB + 64KB SRAM
banks), RTL simulation, cycles from "input ready" to "12 outputs stored":

| | Cycles per inference | At 71.5MHz | At 125MHz | Speedup |
|---|---|---|---|---|
| CPU, existing code (`bench/kws/kws.c`, -O2) | 37,428,582 | 523ms | 299ms | 1 |
| CPU, same code at -O3 | 29,783,697 | 417ms | 238ms | 1.26 |
| CPU, hand-tuned inner loops (new) | 19,178,790 | 268ms | 153ms | 1.95 |
| **Accelerator** | **282,611** | **3.95ms** | **2.26ms** | **132** (68 against the tuned CPU code) |

- The times assume that the accelerator keeps `runs/c9`'s clock
  (71.5MHz guaranteed, 125MHz typical). **That is not shown yet.**
- Outputs are bit-exact: 60 inferences, all 720 outputs as expected. Four of
  the inputs are TFLite's own vectors; the rest are synthetic (noise, smooth,
  low-contrast and flat inputs), with expected values from `kws.c`, which
  matches TFLite. So the published accuracy (90.10% / 91.62%) carries over. The
  4,890 real clips were not rerun through the accelerator.
- The first row is the documented run, reproduced here to the cycle
  (149,714,328 for four). The new harness gives 38,012,550 for the same code.

Where the 282,611 cycles go (first inference, rounded):

| Step | Cycles | Share |
|---|---|---|
| 4 pointwise convolutions | 164,400 | 58% |
| 4 depthwise convolutions | 76,700 | 27% |
| First convolution | 29,400 | 10% |
| CPU: lay out the input patches | 5,700 | 2% |
| CPU: softmax, store the result | 3,400 | 1% |
| Average pool, fully connected | 3,000 | 1% |

2.62M multiply-accumulates: 9.3 per cycle on average, out of 16.

## How it works

```
 core (EX) ──────────────┐
                         ├─ dmem_banked (64KB, one 32-bit port)
 loader ──┐              │
          ├─ second leg ─┘   used when the core makes no access
 nn_accel ┘
   sequencer ─ 256-byte operand buffer ─ 4x4 multipliers ─ 4 accumulators ─ requantize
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
  - *Depthwise:* 4 channels at a time, 4 multipliers busy. It also does the
    average pool.
- **Requantization** is TFLite's, both rounding variants.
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

## Size (estimates from generic synthesis, Yosys 0.33, no cell library)

| | Core and bus logic (ACCEL=0) | Accelerator |
|---|---|---|
| Combinational, transistors | 138,260 | 136,190 |
| Flip-flops | 2,722 | 3,667 (2,048 of them the operand buffer) |

So it is **about as large as the core itself**, which is 0.494mm² in `c9`: expect
roughly 0.3 to 0.6mm². The user area has about 7.4mm² not taken by SRAM or
cells. On the Arty: about 2,200 LUTs, 3,250 flip-flops, 17 DSPs.

**Speed:** its longest path is 78 generic gates, against 109 for the core's
multiplier with the same recipe, so it is not expected to set the clock. That
is an indication only; the real check is `asic/unit_timing/unit_timing.sh
nn_accel 8.0 rtl/nn_accel.sv`, then a layout.

## Verification

- **Random operations against a reference model** (`sim/run_nn_accel.sh`):
  - about 3,700 random operations per seed, 4 seeds: shapes, strides, zero
    points, shifts 0–15, rounding ties;
  - a random "core" competes for the port, and its loads are checked;
  - all 64KB of memory are compared after every test, which also catches stray
    writes.
- **It found one bug,** fixed: single rounding with shift 0 did not round.
  Keyword spotting never uses that combination.
- **Planted bugs:** 8 of 9 found. The ninth removed a guard that cannot trigger
  with the present pipeline length.
- **Synthesized gates** (Yosys, generic) pass the same test: 299 operations.
- **Whole user design over Wishbone** (`run.sh soc`), unrelated clocks:
  load, run, read back. Includes stopping the chip in the middle of an
  inference and starting again.
- **The core is undisturbed:** with ACCEL=0, the documented run is unchanged.
  With ACCEL=1 and the accelerator unused, the CPU-only program takes the same
  38,012,550 cycles. The six `tb_core_pipelined_*` tests run pass.
- **Not run:** Sail co-simulation and the arch tests (Sail is not installed
  here), and any timing, layout or power analysis.

## Run

    sim/run_nn_accel.sh                      # the accelerator alone
    bench/kws_accel/run.sh accel 60          # keyword spotting, 60 inputs
    bench/kws_accel/run.sh cpu | cpu_tuned   # the CPU versions
    bench/kws_accel/run.sh soc               # the whole user design

## Possible next steps

- **Depthwise, 4 pixels at a time:** about 35,000 cycles less (12%), for 12
  more accumulators.
- **Sleep instead of polling:** the core spins for 97% of the inference; a
  stall-until-done would save power.
- **Wider memory access** (two banks per cycle) is the way to a large further
  gain, since the single 32-bit port is now busy 97% of the time.
