#!/usr/bin/env bash
# The project folder for ChipFoundry, in the layout of their caravel_user_project template:
#   make_submission.sh <run dir of the final layout> <out dir>
# It sends nothing. The layout has ChipFoundry's SRAM in it: never commit the folder, never put it on GitHub.
# Their `cf push` uploads three files: gds/, verilog/rtl/user_defines.v and .cf/project.json. Steps after this, which
# need the owner's account (and decision): docs/submission.md.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"; run="$(cd "$1" && pwd)"; o="$2"; top=user_project_wrapper
case "$(realpath -m "$o")/" in "$root"/*) echo "choose a folder outside the repository"; exit 2;; esac
[ ! -e "$o" ] || { echo "$o exists"; exit 2; }
last() { ls -d "$run"/$1 | tail -1; }
mkdir -p "$o"/{gds,verilog/rtl,verilog/gl,lvs/$top,.cf}
# Not compressed: their checker (cf-precheck 053b6d2 with caravel-lite 6270660) crashes on a .gds.gz.
cp "$(last "*-magic-streamout/$top.gds")" "$o/gds/$top.gds"
# The precheck's copy: the netlist with supplies that was compared with the layout.
nl="$run/precheck/verilog/gl/$top.v"; [ -f "$nl" ] || nl="$(last "*-openroad-fillinsertion/$top.pnl.v")"
cp "$nl" "$o/verilog/gl/$top.v"
cp "$here/user_defines.v" "$o/verilog/rtl/"; cp "$here/lvs_config.json" "$o/lvs/$top/"; cp "$root"/{LICENSE,NOTICE} "$o/"
python3 - "$root" "$o" <<'P'
import hashlib, json, re, shutil, sys
root, o = sys.argv[1:]
cfg = json.load(open(f"{root}/asic/caravel_wrapper/config_accel.json"))
files = [f.replace("dir::../../", "") for f in cfg["VERILOG_FILES"] if "blackbox" not in f]
for f in files: shutil.copy(f"{root}/{f}", f"{o}/verilog/rtl/")
d = dict(re.findall(r"`define\s+(\w+)\s+(\S+)", open(f"{o}/verilog/rtl/user_defines.v").read()))
def mode(v):
    while v.startswith("`"): v = d[v[1:]]
    return v
sha = hashlib.sha256(open(f"{o}/gds/user_project_wrapper.gds", "rb").read()).hexdigest()
json.dump({"project": {"name": "riscv-cpu", "type": "digital", "user": "unknown", "version": "1", "user_project_wrapper_hash": sha,
    "submission_state": "Draft", "gpio_config": {str(p): mode(d[f"USER_CONFIG_GPIO_{p}_INIT"]) for p in range(5, 38)}}},
    open(f"{o}/.cf/project.json", "w"), indent=2)
open(f"{o}/README.md", "w").write(f"""# riscv-cpu

A pipelined RV32IM core with a neural-network accelerator (64 INT8 multipliers), 4KB of program and 64KB of data memory
in 17 CF_SRAM_1024x32, in Caravel's user area. Caravel's management core loads, starts and reads it over Wishbone.

| | |
|---|---|
| Top | `user_project_wrapper`, one flat block |
| Supply used | vccd1/vssd1, 1.8V |
| Clock | `user_clock2`; the Wishbone side runs on `wb_clk_i` |
| Pads used | `mprj_io[16]`, output: the program has ended |
| Source | `verilog/rtl`, SystemVerilog, with the defines {', '.join('`' + x + '`' for x in cfg['VERILOG_DEFINES'])} |
""")
P
(cd "$o" && find . -type f ! -name SHA256SUMS | sort | xargs sha256sum > SHA256SUMS)
du -sh "$o"/* "$o/.cf"
