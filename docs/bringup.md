# First tests of the real chip

What to do when the chips arrive, in order, with what to expect from the layout's simulations. The chip comes on
ChipFoundry's evaluation board; their board files and tools: github.com/chipfoundry/caravel_board.

**Needed:** the board with a chip, a micro-USB cable (power, and programming the flash), a 3.3V USB serial adapter on
header J4, a multimeter that reads milliamps. For steps 4 and 5: a bench supply for 1.8V. Useful: an oscilloscope.

## Prepare

```
pip install pyftdi pyserial
git clone https://github.com/chipfoundry/caravel_board
VWW=<vww_96_int8.tflite> PYTHON=<Python with ai-edge-litert> sw/bringup/build.sh caravel_board <out>
```
`sw/bringup/bringup.c` runs on Caravel's own small processor, tests our part and reports over the serial port.

## 1. The board without our part

Flash and run ChipFoundry's `firmware/chipignite/blink`. The LED blinks, and the tool shows manufacturer `0456`.
If not, the problem is the board or Caravel, not our design.

## 2. Our tests

Start `sw/bringup/host.py <serial port>`, flash `<out>/bringup.hex` with `caravel_hkflash.py`, press reset.

| Line | What works if it says ok | If not |
|---|---|---|
| `registers` | our supply, our clock, the bus | nothing after `registers:`: no supply at vccd1 (jumper J3), or no clock |
| `program memory`, `data memory` | every word of the 17 SRAMs, twice | the address shows which 4KB block; one bad block on one chip is a manufacturing defect: try another chip |
| `core` | our processor: loop, multiply, divide | with good memories, the core or its clock |
| `keyword spotting` | the accelerator, 4 inputs, all outputs compared; about 224,800 cycles | `status` 4: wrong outputs, 8: a misaligned access, 100: it never ended |
| `visual wake words` | 2 pictures, answers compared | |
| `steps failed: 0` | | the LED stays off |

All at the board's 10MHz. Repeat on at least 5 chips before concluding anything from a failure.

## 3. Speed at 1.8V

The same program goes on by itself: 4,000 inferences at each speed from 50MHz, all outputs compared, until the first
failure. `host.py` adds the clock it measured; a speed counts only if the two agree within 2%. The clock is also on
GPIO 15 for an oscilloscope.

- Expected from the layout: 125MHz typical (1.80V, 25C), and the SRAM's own limit.
- **The board may stop before the chip does.** Caravel's clock generator makes 90 to 214MHz in its designers' simulation,
  but ChipFoundry's board guide gives about 100MHz as its maximum. Our clock can use its output undivided. Asked for a speed it
  can't make, it runs at the nearest one: trust the measured clock only.
- After a failure press reset. At a speed that is too high our part can stop answering the bus; the last line then
  says which speed it was.

## 4. Power

Cut the trace at jumper J3 and feed vccd1 from the bench supply through the meter: that is our part alone (the board
feeds the rest). The program ends in a loop that says what it is doing; read the current for each:

| Loop | Expected at 1.80V, 25C |
|---|---|
| our clock stopped | the layout's 0.53mW (0.3mA) was with 100MHz supplied; less at 10MHz |
| keyword spotting, 10MHz | 17mW (9mA) |
| keyword spotting, 75MHz | 125mW (70mA) |

Energy per inference = voltage x current x time of the run / number of inferences. Expected: 93.7uJ (the program runs
a generated input; real clips need 89.7uJ).

## 5. Voltage

Repeat 3 and 4 at 1.60, 1.70, 1.80, 1.90V (never above 1.95V; vccd1 only, the rest of the board stays at 1.8V), and if
possible warm and cold. Expected from the layout's timing: at least 76MHz at 1.60V and -40C.
ChipFoundry has to confirm that the SRAM may run below 1.62V.

## What these tests do not show

- Why a chip fails: there is no scan chain. What there is: the memory addresses, the cycle count, and the program
  counter and state on Caravel's logic analyzer (`rtl/user_project_wrapper.sv`).
- Visual wake words at full speed: Caravel's bus loads a picture more slowly than we process it.

## Tested before the chip exists

`bench/caravel/run_caravel_test.sh bringup` runs the program, shortened, on the whole chip in simulation (RTL, no wire delays; 2027-01-01):

- **Healthy chip: pass.** Every step ok, keyword spotting with 0 wrong outputs in 58,924 cycles, also with the clock generator at 100MHz and, undivided,
  at 200MHz. The measured clocks were within 4% of the intended ones. 200MHz says something about the program, nothing about the chip's speed.
- **With a stuck address bit (`FAULT=1`): found.** It lists the wrong addresses; the later steps and the speed test fail too.
- **With the text read from the real serial pin (`PART=vww`, `speed`, `power`; 2027-01-02): pass.** Visual wake words on one picture, the speed
  test, and one round of the power loops with short runs: every line as expected.
- **Not simulated:** the board's own 10MHz clock (40MHz here) and its full-length runs; any effect of wires or voltage. `host.py` was tried on a pretend serial port.
