# Times the writes of load.c at our design's Wishbone port.
import cocotb
from cocotb.triggers import RisingEdge
from cocotb.utils import get_sim_time
from caravel_cocotb.caravel_interfaces import test_configure, report_test
NAMES = ["loop in flash, as run_program.c", "loop in RAM", "no flash read, unrolled, in RAM",
         "fast flash clock, loop in flash", "fast flash clock, loop in RAM", "fast flash clock, unrolled, in RAM"]

@cocotb.test()
@report_test
async def load(dut):
    env = await test_configure(dut, timeout_cycles=400_000)
    w = dut.uut.chip_core.mprj
    t = [[] for _ in NAMES]
    async def watch():
        while True:
            await RisingEdge(w.wbs_ack_o)
            a = w.wbs_adr_i.value.integer
            if (a >> 16) == 0x3002 and w.wbs_we_i.value == 1: t[(a & 0xFFFF) >> 10].append(get_sim_time("ns"))
    cocotb.start_soon(watch())
    await env.wait_mgmt_gpio(1)            # firmware: the words it read back are right
    await RisingEdge(w.wb_clk_i); a = get_sim_time("ns"); await RisingEdge(w.wb_clk_i); clk = get_sim_time("ns") - a
    for n, x in zip(NAMES, t):
        d = (x[-1] - x[8]) / (len(x) - 9)  # without the first words
        cocotb.log.info(f"[TEST] {n}: {len(x)} words, {d:.0f}ns a word = {d / clk:.1f} clocks of {clk}ns, {4000 / d:.2f}MB/s")
