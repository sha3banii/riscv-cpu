# MLPerf Tiny keyword spotting on the core (CPU only, INT8)

MLPerf Tiny's reference DS-CNN (`kws_ref_model.tflite`, from mlcommons/tiny)
run with integer kernels in C (`kws.c`) that are **bit-exact** with TFLite's
reference kernels. So the model's published accuracy (about 92% on the Speech
Commands v2 test set) carries over unchanged.

| File | What it is |
|---|---|
| `kws_ref.py` | the integer arithmetic in NumPy, checked against TFLite; exports `kws_model.h` and test vectors |
| `kws.c` | the C kernels; `-DHOST` builds a native checker, otherwise a program for the core |
| `kws_model.h` | generated: weights, folded biases, multipliers, softmax parameters, 4 self-check vectors |

The integer rules, all found by comparing every intermediate tensor with
TFLite's `BUILTIN_REF` kernels (TensorFlow 2.22):
- multipliers: `input_scale * filter_scale / output_scale` in double precision,
  then `QuantizeMultiplier`;
- convolutions and depthwise convolutions: gemmlowp two-step rounding;
- fully connected: single rounding;
- average pool: TFLite's rounded division;
- softmax: gemmlowp fixed-point `exp` and reciprocal.

## Results (2026-12-21)
- `kws_ref.py check`: the NumPy model matches TFLite exactly on 1,000 random
  inputs, every layer.
- `kws.c` native build: matches TFLite on 5,000 random inputs, all 12 outputs.
- On the core (SRAM memories, LOAD_FMT_WB, with a 32KB + 64KB memory
  configuration; the Caravel chip's 12KB + 16KB is too small for this model,
  see docs/caravel_soc.md):
  - 4 inferences, all 48 outputs equal to TFLite's;
  - **≈37.4M cycles per inference** (149,714,329 for four): ≈537ms at
    69.6MHz (guaranteed), ≈210ms at 178MHz (typical). A first,
    unoptimized version.

## Run
    kws_ref.py check  <model.tflite> [n]
    kws_ref.py export <model.tflite> kws_model.h [n_tests]
    kws_ref.py vectors <model.tflite> vec.bin <n>; gcc -O2 -DHOST kws.c -o kws_host; ./kws_host vec.bin
    riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -O2 -nostdlib -nostartfiles -ffreestanding \
        -T ../../sw/coremark/link.ld ../../sw/coremark/crt0.S kws.c -lgcc -o kws.elf
TensorFlow runs from a venv (`~/tools/kws_env`: Ubuntu's Python, pip via
get-pip.py; the model comes from mlcommons/tiny,
`benchmark/training/keyword_spotting/trained_models/`).
