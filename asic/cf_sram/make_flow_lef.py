#!/usr/bin/env python3
"""flow.lef: the vendor's LEF with antenna gate areas on the input pins.

The vendor's LEF has none, so antenna checking and repair skip every net's SRAM
end. The integration guide (1.2.4) says each input except the clock loads like a
minimum gate; the smallest input in sky130_fd_sc_hd is 0.126um2 (dfxtp_1/D), so
assume that for all of them -- conservative for the clock. An assumption: ask
ChipFoundry for the real numbers before a tapeout.
"""
import re, pathlib
here = pathlib.Path(__file__).parent
t = (here / "vendor/lef/CF_SRAM_1024x32.lef").read_text()
n = 0
def pin(m):
    global n
    if "DIRECTION INPUT" not in m[0] or "USE SIGNAL" not in m[0]: return m[0]
    n += 1
    layer = re.search(r"LAYER (\w+)", m[0])[1]
    return re.sub(r"(\n\s*)PORT", rf"\1ANTENNAGATEAREA 0.126 LAYER {layer} ;\1PORT", m[0], count=1)
t = re.sub(r"PIN (\S+)\n.*?END \1", pin, t, flags=re.S)
(here / "flow.lef").write_text(t)
print(n, "input pins")
