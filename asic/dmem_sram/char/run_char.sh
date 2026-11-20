#!/usr/bin/env bash
# SPICE characterization of the published sky130_sram_1kbyte_1rw1r_32x256_8
# macro with OpenRAM's sram_char.py (no analytical model), one run per PVT
# corner matching the ASIC flow's STA corners:
#   TT 1.80V  25C   (nom_tt_025C_1v80)
#   SS 1.60V 100C   (max_ss_100C_1v60)
#   FF 1.95V -40C   (min_ff_n40C_1v95)
# Uses ngspice and Python packages from nixpkgs (nothing installed system-
# wide), the volare-installed sky130A PDK's transistor models, and the
# macro's own netlist from ~/tools/sky130_sram_macros.
#
# Usage: ~/tools/sram_char/run_char.sh [corner ...]   (default: all three)
# Output: ~/tools/sram_char/out_<corner>/*.lib, logs in char_<corner>.log
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
pdk_root=$(ls -d ~/.volare/volare/sky130/versions/*/ | head -1)
# The published netlist, fixed and trimmed by make_wrapped_netlist.py (the
# wrapper/device-name fixes, plus OpenRAM-style trimming of the bitcell
# array to the accessed row and column). Was: hierarchy-only wrapper so its array levels
# match the probe paths OpenRAM 1.2.x generates (no device changes).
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
