# How the chip compares (2026-12-30)

Our figures: the final layout (`docs/nn_accel.md`), **simulated, not silicon**. The others: measured chips, unless noted.
All MLPerf Tiny rows run the same keyword-spotting task (accuracy at least 90%); the network has about 2.62M
multiply-accumulates (counted on our design).

## What doesn't depend on the process: cycles and use of the multipliers

| | Multipliers | Cycles per inference | Multipliers at work |
|---|---|---|---|
| **Ours** | 64 | **53,153** | **77%** |
| Andes AnDLA I370 (on an FPGA, 60MHz) | 64 | 84,083 | 49% |
| Asygn ColibryNPU | 16 (derived from 9.6 GOPS at 300MHz) | 170,354 | 96% |
| Arm Ethos-U55 in Renesas RA8P1 | 256 | 54,500 | 19% |
| GreenWaves GAP9 | not compared | 175,723 | |
| Syntiant NDP120 | not compared | 134,072 | |

Cycles = accelerator clock / published throughput. Use = 2.62M / (cycles x multipliers), assuming every chip runs the
reference network's operation count. Theirs include their system's overheads, such as Andes' external DDR3 memory.

## Energy per inference

"Ours, scaled" divides 99.2µJ by DeepScaleTool's energy factor from 130nm (power x delay: 4.5 to 40nm, 8.4 to 22nm).

| | Process, core voltage | Measured | Ours, scaled to that process |
|---|---|---|---|
| **Ours** | 130nm, 1.8V | **99.2µJ** (simulated, with glitches) | |
| Syntiant NDP120 | 40nm, 0.9V / 1.1V | 31.5 / 43.8µJ | about 22µJ |
| GreenWaves GAP9 | 22nm, 0.65V / 0.8V | 18.6 / 26.7µJ | about 12µJ |
| Asygn ColibryNPU (preview) | not published, 0.76V / 1.2V | 8.1 / 17.8µJ | |
| ST STM32U385, no accelerator | Cortex-M33, 96MHz | 245 to 252µJ | |
| ST STM32L4R5, no accelerator | Cortex-M4, 120MHz | 1,364 to 1,431µJ | |

- **Not like for like, in our favour:** ours leaves out Caravel, pads and voltage regulators. GAP9's was measured at the
  evaluation board's battery input. Both GAP9 and the NDP120 carry other blocks for other uses. Treat a lead below 2x as a tie.
- **Scaling is rough:** the factors come from Intel's processes at their usual voltages, not from sky130 at 1.8V, and the
  SRAM scales less than logic. The original paper (Stillmaker and Baas) was not reachable to cross-check.

## Against NVIDIA's open accelerator with as many multipliers (NVDLA `nv_small`)

Built here from NVIDIA's RTL, on the same sky130 library with the same recipe (`asic/power/synth.sh`), so no scaling between processes. Before
layout. One of its own convolution tests gives NVIDIA's published checksum, and the layers below give the right outputs.

**Relative to its logic, ours does 3 to 8 times as much work.** Inferences per second and mm², at the same clock, NVDLA = 1:

| | Same clock, any size | Per mm² of accelerator logic | Per mm² with memory |
|---|---|---|---|
| Keyword spotting | 2.0x | **7.9x** | 6.5x (ours with 48KB) |
| Visual wake words | 1.5x | **6.0x** | not compared: weights outside the chip in both |
| **Visual wake words, reduced network** (below) | 1.9x | **7.6x** | **5.0x** (ours with 64KB) |
| Image classification | 0.77x | **3.1x** | about 1.2x (ours with the 128KB it would need, not built) |

- Areas: 0.678mm² (RTL after `r11`) against 2.70mm², which leaves out NVDLA's pooling and normalization units, in its favour. Memory at our SRAM's
  0.030mm² per KB, NVDLA with its 139KB. A smaller buffer is possible for NVDLA; its data and weights also need memory outside, not counted here.
- Image classification with memory is a tie: both are then mostly SRAM.
- Running row by row and dropping unused channels would cut what ours needs to 57 to 68KB for visual wake words and 95 to 107KB for image classification
  (docs/design-notes.md, 2026-12-31). Visual wake words now runs that way in 64KB in simulation, 162,800 cycles. It helps NVDLA too, see below.
- **The reduced network on both** (`bench/nvdla/run.sh`): 162,800 cycles for ours, the whole program with strips, copying and pooling; 308,900 for NVDLA, the sum of its 28 convolution
  layers, each simulated in its real shape with every output right. In NVDLA's favour: two operations always queued, pooling left out, whole feature maps from an ideal memory outside that is not
  counted in its area. Memory latency of 1 or 20 cycles makes no difference (0.1%).
  - Leaving out unused channels gains NVDLA less (376,000 to 308,900): it is limited by outputs, 1.5 cycles each, more than by multiplications. 20% of its multipliers are in use, 37% of ours.
  - **The least favourable view for ours:** an NVDLA that reaches its specified output per cycle and needs only the same 64KB in total: still 2.3x per mm². With its real cycles and 64KB: 3.4x.
- Energy per keyword-spotting inference: at least 1.1x better, our whole chip against NVDLA's lower bound (below). Not compared for the other networks.

| | Ours | NVDLA small |
|---|---|---|
| Multipliers | 64 | 64 |
| Logic, without memories | **0.665mm²** | **3.10mm²**, 2.70mm² without its pooling unit (normalization unit left out of both) |
| Memory of its own | 0.5KB, in the logic above | 139KB, most of it a 128KB buffer |
| Pointwise layer, 25x5x64 to 64 (8,000 cycles at full use) | 94% in use | 12,843 cycles alone, 12,326 queued: 65% |
| Depthwise layer, 3x3x64 (1,125 cycles at full use) | 2,205 cycles | about 11,300: 8 operations of 1,415 |
| Its own test, 3x3, 128 to 32 channels | not run | 94% in use |
| **Keyword spotting** | **53,153 cycles** | about 106,000 (sum of layers) |

- **Why it is slower on this network:** it finishes one output value per cycle (its specification), and in practice 0.7. Keyword spotting has many
  outputs per multiplication. It also has no depthwise mode: 8 channels go through as an ordinary convolution, 1 of 8 weights not zero.
- **It is a more general design:** larger kernels, look-up tables, its own memory traffic. That is part of its size.
- **Estimated:** the first convolution counts as limited by the output stage; pooling is left out; the memory delivers 8 bytes per cycle.
- **Energy: only a lower bound.** 93% of what the gates show is registers and clock, because Yosys does not add the clock gates that NVDLA's flow
  gets from its synthesis tool. Leaving **all** of that out, its logic takes 16µJ per inference and its buffer 45µJ (at our SRAM's energy per
  bit): **about 60µJ, against 52.7µJ for our whole chip** at the same stage, core included.
- **Speed is not compared:** NVDLA is written for a synthesis tool that moves registers, which ours does not.

## A second MLPerf Tiny network: anomaly detection

The reference network (`ad01_int8.tflite`): ten fully connected layers, 264,192 multiplications, 128 or 640 inputs per output. `bench/ad/run.sh` runs it on
the whole user design in simulation, driven over Wishbone. Every output equals TensorFlow Lite's.

| | Core alone (`r11`'s layout can do this) | **Accelerator with saved sums** (RTL after `r11`) |
|---|---|---|
| Inputs at a time | 1 | 8 |
| **Core cycles per input** | 1,502,000 | **5,000** |
| Multipliers at work | | 83% |
| Time per input at 125MHz (typical) | 12.0ms | 0.04ms |
| Loading weights, on an ideal 40MHz Wishbone master | 272,672 bytes per input, 11.9ms | 292,096 bytes per 8 inputs, 1.6ms per input |

- `r11`'s accelerator takes rows of at most 64 inputs. Saving and loading partial sums lifts that (docs/nn_accel.md).
- **Loading is what limits it now.** The network's 270KB do not fit into 48KB, so its weights come in 9 pieces for every 8 inputs, 40 times as long as
  the computing. A larger batch would share them further but needs memory for its data. Caravel's own core loads 12 to 20 times slower than the ideal master (measured, docs/design-notes.md): 19ms per input at best.

## The other three networks of MLPerf Tiny

Cycles per inference and share of the multipliers at work. **Ours and NVDLA's leave out loading weights from outside**; the chips' are measured, with
everything included. Ours: added up from measured layer shapes (`bench/nets/`), anomaly detection run whole.

| | Multipliers | Image classification | Visual wake words | Anomaly detection |
|---|---|---|---|---|
| **Ours** (RTL after `r11`) | 64 | 364,000 (54%) | 248,000 (47%) | 5,000 (83%), 8 inputs at a time |
| NVDLA small, estimated from simulated layers | 64 | **281,000 (70%)** | 376,000 (31%) | not run |
| Andes AnDLA I370 (FPGA, 60MHz) | 64 | **232,000 (84%)** | **245,000 (48%)** | 51,000 (8%) |
| Asygn ColibryNPU (300MHz) | 16 | 807,000 (97%) | 489,000 (96%) | 17,300 (96%) |
| Arm Ethos-U55 in Renesas RA8P1 (500MHz) | 256 | 170,000 (29%) | 181,000 (16%) | 66,000 (2%) |
| GreenWaves GAP9 (370MHz) | not compared | 228,000 | 416,000 | 65,000 |
| Syntiant NDP120 (98MHz) | not compared | 502,000 | 402,000 | |

Energy per inference, as published, against ours:

| | Image classification | Visual wake words | Anomaly detection |
|---|---|---|---|
| GAP9 (22nm, 0.65V / 0.8V) | 27.7 / 40.4µJ | 40.8 / 58.4µJ | 5.3 / 7.3µJ |
| NDP120 (40nm, 0.9V / 1.1V) | 102 / 139µJ | 72 / 97µJ | |
| ColibryNPU (0.76V / 1.2V) | 49 / 108µJ | 22 / 50µJ | 1.3 / 2.7µJ |
| ST STM32U385, no accelerator | 966µJ | 519µJ | 32µJ |
| **Ours, 130nm, computing only, estimated** | 470 to 690µJ | 280 to 510µJ | about 10µJ |
| Ours scaled to 40nm / 22nm | 105 to 150 / 56 to 82µJ | 63 to 114 / 34 to 61µJ | 2 / 1µJ |
| **Ours, reduced network in 64KB**: 137µJ simulated before layout, about 257µJ expected after | | scaled: about 58 / 31µJ | |

- **Keyword spotting is where we lead** (53,153 cycles, against 84,000 for Andes and about 106,000 for NVDLA). On image classification, NVDLA and Andes are
  ahead in cycles: 3x3 layers with few channels suit them, and we have no memory for sums inside the accelerator. Per area ours is still ahead of NVDLA (above).
- **On a real board ours would be far slower on these three:** the weights don't fit and Caravel loads them at 1 to 2MB/s, 43ms for image classification
  (docs/design-notes.md, 2026-12-30). The others hold them in their own or faster memory.
- **Our energy is a range:** by multiplications (37.9pJ each) or by cycles (1.87nJ each), both from keyword spotting's layout figure at 1.80V, 25C, without reading the
  weights from outside, which would cost about as much again or more.
- **The reduced network** gives the same outputs with 52% of the multiplications; the other chips' figures are for the full one, and could gain from it too.
  After layout is an estimate: keyword spotting went from 53.0 to 99.2µJ, and visual wake words is assumed to grow by the same factor.
- NVDLA's figures use 1.485 cycles per output or 1.06 per 64 multiplications, whichever is more (1.56 per output in depthwise layers), from 7 simulated shapes with no wrong output.

## Chips built only for keyword spotting

DeltaKWS (65nm, 0.78mm²): 36nJ per decision, 89.5% on 12 classes. That is a small recurrent network updated every audio frame, not
this network on a 1-second window, so the energies are not directly comparable, but it is 2,800 times less. A single-purpose
always-on chip is a different class, and ours does not compete with it.

## Scaling factors from 130nm (DeepScaleTool)

| To | Area | Delay | Energy |
|---|---|---|---|
| 65nm | 4.1x | 2.0x | 2.5x |
| 40nm | 11x | 2.6x | 4.5x |
| 28nm | 24x | 2.9x | 6.7x |
| 22nm | 38x | 3.2x | 8.4x |

Energy also follows the voltage squared: 1.8V against 0.8V is 5x on its own.

## Sources

- MLCommons result files: `tiny_results_v1.4` (Asygn, Andes, Renesas, ST), `v1.2`/`v1.3` (Syntiant, ST), `v1.0` (GAP9, with its energy hookup).
  Our older table (design-notes.md, 2026-10-04) has 4.09ms for Andes; its v1.4 result file says 713.6 per second, 1.40ms.
- The other three networks: the same repositories (GAP9 `v1.0`, Syntiant and ST `v1.3`, the rest `v1.4`). Pad speed: tinytapeout.com/specs/gpio.
- DeepScaleTool: arXiv 2102.10195, factors read from the tool on SourceForge. DeltaKWS: arXiv 2405.03905.
- Process of NDP120: TechInsights. Of GAP9: EE Times. Ethos-U55's 256 multipliers: Renesas. ColibryNPU's 9.6 GOPS: Asygn.
