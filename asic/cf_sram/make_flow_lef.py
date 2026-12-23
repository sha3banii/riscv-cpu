#!/usr/bin/env python3
"""flow.lef: the vendor's LEF with antenna gate areas on the input pins.

The vendor's LEF has none, so antenna checking and repair skip every net's SRAM
end. The integration guide (1.2.4) says each input except the clock loads like a
minimum gate; the smallest input in sky130_fd_sc_hd is 0.126um2 (dfxtp_1/D), so
assume that for all of them -- conservative for the clock. An assumption: ask
ChipFoundry for the real numbers before a tapeout.

vpwrac and vpwrpc have a port on each side of the macro. Antenna repair puts its
diodes at the right one while the router may pick the left, 400um away (10
violations in runs/c4), so only one is kept. The left: at the right one the
router's wire only abuts the pin's edge, with no overlap (runs/c6; Magic's
extraction calls it open).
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
    if m[1] in ("vpwrac", "vpwrpc"):
        ports = re.findall(r"\n\s*PORT\n.*?\n\s*END(?=\n)", m[0], re.S)
        assert len(ports) == 2, m[1]
        return pin_text(m[0].replace(ports[1], "", 1), layer)
    return pin_text(m[0], layer)
def pin_text(text, layer):
    return re.sub(r"(\n\s*)PORT", rf"\1ANTENNAGATEAREA 0.126 LAYER {layer} ;\1PORT", text, count=1)
t = re.sub(r"PIN (\S+)\n.*?END \1", pin, t, flags=re.S)
(here / "flow.lef").write_text(t)
print(n, "input pins")
