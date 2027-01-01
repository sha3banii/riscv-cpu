#!/usr/bin/env bash
# run.sh on many images, split over JOBS simulations (default 4) that run at the same time:   run_many.sh <vww_96_int8.tflite> <images.npy>
# Each part has its own memory files. Ends with an error unless every image of every part ran and gave TensorFlow Lite's outputs.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; j="${JOBS:-4}"; o="${OUT:-$(mktemp -d)}"; mkdir -p "$o"; [ -n "${OUT:-}" ] || trap 'rm -rf "$o"' EXIT
n="$("${PYTHON:-python3}" -c "
import sys, numpy as np; x = np.load(sys.argv[1]); print(len(x))
for k, p in enumerate(np.array_split(x, int(sys.argv[3]))): np.save(f'{sys.argv[2]}/part{k}.npy', p)" "$2" "$o" "$j")"
pids=(); for ((k = 0; k < j; k++)); do OUT="$o/$k" "$here/run.sh" "$1" "$o/part$k.npy" > "$o/$k.txt" 2>&1 & pids+=($!); done
bad=0; for p in "${pids[@]}"; do wait "$p" || bad=1; done
grep -hE "^model|images,|FAIL|ERROR|Error" "$o"/[0-9]*.txt | cut -c1-110 || true
ran="$(awk '/ images, .* 0 wrong$/ {s += $1} END {print s + 0}' "$o"/[0-9]*.txt)"; echo "$ran of $n images with the same outputs as TensorFlow Lite"
[ $bad = 0 ] && [ "$ran" = "$n" ] && echo "ALL TESTS PASSED"
