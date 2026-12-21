#!/usr/bin/env bash
# SPICE characterization of the published sky130_sram_2kbyte_1rw1r_32x512_8
# macro: the same method as asic/dmem_sram/char/run_char.sh (see that
# script and docs/design-notes.md 2026-11-10..19), with that directory's
# make_wrapped_netlist.py and OpenRAM fixes. The trimmed netlist keeps
# the probed cell's row and column: 128 rows x 128 columns, 4 words per
# row, so address all-ones, bit 31 = row 127, column 127.
#
# Usage: asic/sram2k/char/run_char.sh [corner ...]   (default: all three)
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
pdk_root=$(ls -d ~/.volare/volare/sky130/versions/*/ | head -1)
src=~/tools/sky130_sram_macros/sky130_sram_2kbyte_1rw1r_32x512_8/sky130_sram_2kbyte_1rw1r_32x512_8.sp
TRIM_ROW=127 TRIM_COL=127 python3 "$here/../../dmem_sram/char/make_wrapped_netlist.py" \
    "$src" "$here/sram_wrapped.sp" "$here/sram_trimmed.sp"
netlist=$here/sram_trimmed.sp
corners=("$@")
[ ${#corners[@]} -eq 0 ] && corners=(TT_1p8V_25C SS_1p6V_100C FF_1p95V_n40C)

. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
nix-shell -p ngspice python3 python3Packages.numpy python3Packages.scipy python3Packages.scikit-learn --run "
  export PYTHONUNBUFFERED=1 PDK_ROOT=$pdk_root OPENRAM_HOME=$HOME/tools/OpenRAM/compiler OPENRAM_TECH=$HOME/tools/OpenRAM/technology
  cd $here
  for c in ${corners[*]}; do
    echo \"started \$c at \$(date)\"
    ( mkdir -p tmp_\$c; OPENRAM_TMP=$here/tmp_\$c python3 $HOME/tools/OpenRAM/sram_char.py -v -k char_\$c.py $netlist > char_\$c.log 2>&1; echo \"finished \$c (exit \$?) at \$(date)\" ) &
  done
  wait
"
ls -la "$here"/out_*/*.lib 2>/dev/null
