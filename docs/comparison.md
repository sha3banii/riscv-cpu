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

## A second MLPerf Tiny network: anomaly detection

`bench/ad/run.sh` runs the reference network (`ad01_int8.tflite`: ten fully connected layers, 264,192 multiplications) on the
whole user design in simulation, driven over Wishbone. All 1,280 output bytes of two inputs equal TensorFlow Lite's. **The accelerator does not
help with it; the core does the work:**

| Per input window | |
|---|---|
| Core cycles | **1,502,000**, 5.7 per multiplication: 12.0ms at 125MHz, 20.9ms at 72MHz |
| Loading weights | 272,672 bytes in 7 pieces: 11.9ms on an ideal 40MHz Wishbone master (Caravel's own core would be slower) |

Two limits of the design cause this:
- **A row of at most 64 inputs.** The accelerator loads a bias at the start of every row and rounds to 8 bits at its end, so a longer row can't be
  split without changing the results. These layers have 128 and 640 inputs (one has 8).
- **48KB of data memory.** The network has about 270KB of weights and biases, so it has to be loaded in pieces for every input, or for every batch.

Lifting the first would take little: a longer row counter and a place for the longer rows' inputs. The 24-bit sums are enough (22 bits in the worst case for this
network). One input at a time would then use one of the eight rows, at least 33,000 cycles, and eight windows together all of them, at least 4,100 each. The second needs more SRAM
or another network. So the chip suits small convolutional networks like the keyword-spotting one, not large fully connected ones.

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
- DeepScaleTool: arXiv 2102.10195, factors read from the tool on SourceForge. DeltaKWS: arXiv 2405.03905.
- Process of NDP120: TechInsights. Of GAP9: EE Times. Ethos-U55's 256 multipliers: Renesas. ColibryNPU's 9.6 GOPS: Asygn.
