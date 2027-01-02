# The board's first-test program (sw/bringup/bringup.c, its short SIM version) on the whole chip. Collects the text it
# writes to an unused address of ours, and measures our real clock in the speed test.
# PART=vww, speed or power: visual wake words, the speed test, or the loop for the ammeter, with the text read from the UART's pin.
# FAULT=1 (run_caravel_test.sh): one address bit of our loader is stuck, and the program has to say so.
import os, re
import cocotb
from cocotb.triggers import RisingEdge, Timer
from cocotb.utils import get_sim_time
from caravel_cocotb.caravel_interfaces import test_configure, report_test, UART
FAULT = bool(os.environ.get("FAULT"))

RUN = r"status 00000000, wrong outputs 0, cycles 5\d{4}: "
WANT = {
    "vww": ["", "riscv-cpu bring-up", "registers: ok", "program memory: ok", "data memory: ok", "core: ok", "flash: fast",
            "visual wake words: right ok", "steps failed: 0", "END"],
    "speed": ["SPEED 100MHz start", f"SPEED 100MHz end, {RUN}ok", "SPEED 200MHz start", f"SPEED 200MHz end, {RUN}ok",
              "fastest with all outputs right: 200MHz", "END"],
    "power": ["POWER our clock stopped, 20s", "POWER keyword spotting without a pause, at the board's clock", RUN,
              "POWER keyword spotting without a pause, at 75MHz", RUN, "POWER our clock stopped, 20s"],
}
async def over_uart(env, part):
    cocotb.log.setLevel("INFO"); uart = UART(env)
    for want in WANT[part]:
        line = await uart.get_line()
        ok = re.fullmatch(want, line)
        (cocotb.log.info if ok else cocotb.log.error)(f"[TEST] {line!r} {'as expected' if ok else 'WRONG, expected ' + want}")

@cocotb.test()
@report_test
async def bringup(dut):
    env = await test_configure(dut, timeout_cycles=8_000_000)
    w = dut.uut.chip_core.mprj
    if os.environ.get("PART"): return await over_uart(env, os.environ["PART"])
    text = [""]; speeds = {}                     # {intended MHz: [measured while our clock comes from the clock generator]}
    async def clock():
        while True:
            await Timer(20, "us")
            a = get_sim_time("ps")
            for _ in range(32): await RisingEdge(w.user_clock2)
            f = 32e6 / (get_sim_time("ps") - a)
            m = re.match(r"SPEED (\d+)MHz start", text[-2]) if len(text) > 1 and not text[-1] else None
            if m and f > 45: speeds.setdefault(int(m[1]), []).append(f)        # the board's clock is 40MHz here
    cocotb.start_soon(clock())
    while "END" not in text:
        await RisingEdge(w.wbs_ack_o)
        if w.wbs_we_i.value == 1 and w.wbs_adr_i.value.integer == 0x30000010:
            c = chr(w.wbs_dat_i.value.integer & 0xFF)
            if c == "\n": cocotb.log.info(f"[TEST] {text[-1]}"); text.append("")
            else: text[-1] += c
    t = "\n".join(text)
    for m, f in speeds.items(): cocotb.log.info(f"[TEST] meant {m}MHz: measured {min(f):.1f} to {max(f):.1f}MHz, {len(f)} times")
    steps = ("registers", "program memory", "data memory", "core", "keyword spotting")
    good = all(re.search(rf"^{s}: (status 00000000, wrong outputs 0, cycles \d+: )?ok$", t, re.M) for s in steps) \
        and "steps failed: 0" in t and len(re.findall(r"MHz end, .*ok", t)) == 2 \
        and list(speeds) == [100, 200] and all(len(f) > 5 and abs(x / m - 1) < 0.05 for m, f in speeds.items() for x in f)
    if FAULT: good = not good and "wrong words" in t and "steps failed: 0" not in t and "registers: ok" in t
    if not good: cocotb.log.error("[TEST] wrong")
