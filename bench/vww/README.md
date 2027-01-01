# Visual wake words in 64KB

MLPerf Tiny's visual wake words network (person or no person, 96x96 pixels) on the core and its accelerator, with 4KB of program and
64KB of data memory: `run.sh <vww_96_int8.tflite> [n | images.npy]`. All weights stay on the chip. The outputs equal TensorFlow Lite's.

- `vww_model.py` leaves out the channels nothing depends on (`../nets/prune.py`), lays out the memory, writes the accelerator's operations, and runs
  them on a plain Python model of the accelerator first.
- **Accuracy: 84.8%** on MLPerf's list of 1,000 test pictures (no person 93.4%, person 76.2%; its minimum is 80%). `coco_images.py` downloads and prepares
  them, `run_many.sh <vww_96_int8.tflite> <images.npy>` runs them in 4 simulations at the same time (4 minutes): all 1,000 outputs equal TensorFlow Lite's.
- On the whole Caravel chip: `../caravel/run_caravel_test.sh vww`, firmware `sw/caravel_fw/run_vww.c`. The images are plain RGB there.
- `vww.c` is the program (669 words). `tb_vww.sv` drives the whole user design over Wishbone.

**Memory (bytes):** weights 34,752, parameters 8,960, operation lists 1,536, feature maps 19,696, about 200 free, 384 for constants, stack and results.

**In strips:** the first 8 layers' maps would not fit. So the host writes 8 image rows (2,304 bytes) and starts the core, 12 times per image. Each pass runs one
list of operations over all 8 layers and leaves one row of layer 7's output; the rows that the next pass needs too are copied. The last pass also
runs the other layers, on whole maps.

- The image is stored in 4 blocks of 3 rows, one per output row, in columns of 8 bytes: a 3x3 kernel's inputs are 48 bytes in one piece. The accelerator reads packed RGB
  directly, with the weights stored for 4 pixel positions within the 8 bytes. Rows that two blocks need are copied by the accelerator.
- Depthwise operations on strips have rows and columns exchanged, and their kernels turned: the accelerator reuses inputs along the second direction.
- Buffers share places where one is no longer needed: layer 6's new rows with layer 2's, the first layer's operations with layer 7's last rows. So the core
  writes those operations again for every image.
- Three channels had a shift beyond the accelerator's 15. Their multipliers are rescaled, and checked for every sum that can occur.
