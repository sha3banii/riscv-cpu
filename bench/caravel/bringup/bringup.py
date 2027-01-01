# The board's first-test program (sw/bringup/bringup.c, its short SIM version) on the whole chip. Collects the text it
# writes to an unused address of ours, and measures our real clock in the speed test.
# FAULT=1 (run_caravel_test.sh): one address bit of our loader is stuck, and the program has to say so.
import os, re
import cocotb
from cocotb.triggers import RisingEdge, Timer
from cocotb.utils import get_sim_time
from caravel_cocotb.caravel_interfaces import test_configure, report_test
FAULT = bool(os.environ.get("FAULT"))

@cocotb.test()
@report_test
async def bringup(dut):
    env = await test_configure(dut, timeout_cycles=8_000_000)
    w = dut.uut.chip_core.mprj
    text = [""]; mhz = []
    async def clock():
        while True:
            await Timer(20, "us")
            a = get_sim_time("ps")
            for _ in range(32): await RisingEdge(w.user_clock2)
            mhz.append(32e6 / (get_sim_time("ps") - a))
    cocotb.start_soon(clock())
    while "END" not in text:
        await RisingEdge(w.wbs_ack_o)
        if w.wbs_we_i.value == 1 and w.wbs_adr_i.value.integer == 0x30000010:
            c = chr(w.wbs_dat_i.value.integer & 0xFF)
            if c == "\n": cocotb.log.info(f"[TEST] {text[-1]}"); text.append("")
            else: text[-1] += c
    t = "\n".join(text)
    cocotb.log.info(f"[TEST] our clock was between {min(mhz):.1f} and {max(mhz):.1f}MHz")
    steps = ("registers", "program memory", "data memory", "core", "keyword spotting")
    good = all(re.search(rf"^{s}: (status 00000000, wrong outputs 0, cycles \d+: )?ok$", t, re.M) for s in steps) \
        and "steps failed: 0" in t and len(re.findall(r"MHz end, .*ok", t)) == 2 and 115 < max(mhz) < 125
    if FAULT: good = not good and "wrong words" in t and "steps failed: 0" not in t and "registers: ok" in t
    if not good: cocotb.log.error("[TEST] wrong")
