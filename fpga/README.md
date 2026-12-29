# The accelerator design on the Arty A7-35T

`rtl/fpga_top_kws.sv`: the chip's core, 16KB + 48KB of memory and the neural-network accelerator, in the
chip's configuration and cycle for cycle the same. The keyword-spotting program and four
inputs are in the bitstream; LED 0 lights if all outputs are right, LED 1 if not.
Not tried on a board: the goal was that it fits and meets timing.

## Result (2026-12-28)

**These are of the accelerator as of 2026-12-28.** The faster one of 2026-12-29 takes 53,134 cycles, but **does not meet
75MHz**: three placements, fully routed, reach 62.8, 70.6 and 72.1MHz (seeds 1, 3, 4). The paths are over 80% wires. At
72MHz it would still be faster per inference than before: 0.74ms against 0.81ms. 16,868 LUTs before sharing, 6,869 flip-flops, the same DSP blocks and
block RAM.

Yosys 0.72 and openXC7's nextpnr, placed and routed for the XC7A35T:

| | Used | Of | |
|---|---|---|---|
| **Clock** | **75MHz, met** | | reaches 78.9MHz |
| LUTs, after placement | 12,009 | 20,800 | 58% |
| LUTs before two small ones share a site | 16,585 | 20,800 | 79% |
| Flip-flops | 6,791 | 41,600 | 16% |
| DSP blocks | 84 | 90 | **93%** |
| Block RAM (36Kb) | 16 | 50 | 32% |

- **One keyword-spotting inference: 60,855 cycles, 0.81ms at 75MHz.** Simulated in this configuration: 4 inputs, 0 outputs
  wrong, 256,004 cycles in all, the same as the chip's.
- DSP blocks are the limit: 64 for the accelerator's multipliers, 16 for its four requantizers, 4 for the core.
- The slowest path is the core's: a result just loaded, through the address adder, to the block RAMs' enables. 10.2 of its
  12.7ns are wires.
- **The timing is nextpnr's, not Vivado's,** which isn't available here. For the core alone (`fpga_top_pipelined`, before the accelerator) Vivado
  met 160MHz with 1,587 LUTs; this flow gets 113MHz with 1,973. So
  Vivado would probably do better here too, but that was not measured. nextpnr's log says nothing about hold times.
- An earlier placement of the version with two requantizers reached 73-75MHz.

## Building it

    O=build/fpga/kws                                # not under /tmp: yowasp-yosys can't read there
    OUT=$O bench/kws_accel/run.sh soc               # program and data (imem.hex, dmem.hex)
    fpga/sim.sh $O                                  # simulate this version
    fpga/synth.sh $O 9 96                         # Yosys (yowasp-yosys 0.72), about 2 minutes
    NEXTPNR=... fpga/pnr.sh $O 1 --placer-heap-timingweight 30   # place and route, about 15 minutes

`synth.sh <dir> [CLK_MULT] [CLK_DIV8]` sets the core clock: 100MHz x CLK_MULT / (CLK_DIV8 / 8).
nextpnr is openXC7's `nextpnr-himbaechel`; its chip database is the 50T's, which is the same die. With Vivado (not tried,
it isn't available here): `fpga_top_kws` in `vivado_synth.tcl`, after `fpga/split_hex.py` has split the two images.

## What differs from the chip

`NN_FPGA` replaces only leaf modules that are built from sky130 cells for the ASIC, and the results are the same:

- multipliers and adders: plain arithmetic, so DSP blocks and carry chains;
- the accelerator's operand buffer: distributed RAM instead of latches;
- each 4KB SRAM: one block RAM (`rtl/fpga_sram.sv`).

The 64 INT8 multipliers use one DSP block each. Two INT8 multiplications that share an operand can fit in one; that
was not needed, as they fit.
