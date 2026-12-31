# Visual wake words on the whole chip: Caravel's management core runs run_vww.c. This watches our Wishbone port:
# the answers the firmware reads (compared here too), and when our core is started and stopped.
import os
import cocotb
from cocotb.triggers import RisingEdge, Timer
from cocotb.utils import get_sim_time
from caravel_cocotb.caravel_interfaces import test_configure, report_test

@cocotb.test()
@report_test
async def vww(dut):
    want = [int(x, 16) for x in open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "vww_image.want"))]
    env = await test_configure(dut, timeout_cycles=2_000_000 + 1_000_000 * len(want))
    w = dut.uut.chip_core.mprj
    t0 = on = end = None; busy = 0; got = []
    ms = lambda ns: f"{ns / 1e6:.2f}ms"
    while len(got) < len(want):
        await RisingEdge(w.wbs_ack_o)
        await Timer(1, "ns")                                   # the data changes with the acknowledge
        a, we, now = w.wbs_adr_i.value.integer, w.wbs_we_i.value == 1, get_sim_time("ns")
        if a == 0x30000000 and we:
            run = w.wbs_dat_i.value.integer & 1
            if t0 is None: t0 = now
            elif run:
                on = now
                cocotb.log.info(f"[TEST] our core starts, {ms(now - end - busy)} since the last answer without its own time")
            else: busy += now - on
        elif a == 0x3001_0000 and not we:                      # the firmware checks the program: all is loaded
            cocotb.log.info(f"[TEST] program and network loaded in {ms(now - t0)}"); end = now
        elif a == 0x3002_FFC0 and not we:
            bits = w.wbs_dat_o.value.binstr                        # the upper half was never written: unknown
            cocotb.log.info(f"[TEST] answer word {bits}")
            got.append(int(bits[-16:], 2))
            cocotb.log.info(f"[TEST] image {len(got) - 1}: answer {got[-1]:04x}, expected {want[len(got) - 1]:04x}; {ms(now - end)}, of which our core ran {ms(busy)}")
            end, busy = now, 0
    if got != want: cocotb.log.error("[TEST] wrong answer")
    await env.wait_mgmt_gpio(1)                                # the firmware agrees, and no error bit was set
