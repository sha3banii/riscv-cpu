# flash_fallback.c with a data line that only works at the slower flash clock.
import cocotb
from cocotb.triggers import RisingEdge
from cocotb.handle import Force, Release
from caravel_cocotb.caravel_interfaces import test_configure, report_test
@cocotb.test()
@report_test
async def flash_fallback(dut):
    env = await test_configure(dut, timeout_cycles=300_000)
    w = dut.uut.chip_core.mprj; m = {}; n = [0]
    div = dut.uut.chip_core.soc.core.mgmtsoc_litespisdrphycore_storage; line = dut.uut.chip_core.flash_io1_di
    async def bad():
        on = False
        while True:
            await RisingEdge(w.wb_clk_i)
            z = div.value.is_resolvable and div.value.integer == 0
            if z and not on: line.value = Force(0); on = True; n[0] += 1; cocotb.log.info("[TEST] fast clock: data line broken")
            if on and not z: line.value = Release(); on = False; cocotb.log.info("[TEST] slow clock: data line works")
    async def watch():
        while True:
            await RisingEdge(w.wbs_ack_o)
            a = w.wbs_adr_i.value.integer
            if (a >> 16) == 0x3002 and w.wbs_we_i.value == 1: m[(a & 0xFFFF) >> 2] = w.wbs_dat_i.value.integer
    cocotb.start_soon(bad()); cocotb.start_soon(watch())
    await env.wait_mgmt_gpio(1)
    ok = [m[i] for i in range(16)] == [1,0x5A3C9671,3,0xFFFFFFFF,5,6,0x80000000,8,9,10,11,12,13,14,15,16]
    cocotb.log.info(f"[TEST] returned {m[16]}, divisor {m[17]}, copy right: {ok}, broken {n[0]} times")
    if not (ok and m[16] == 0 and m[17] != 0 and n[0] == 1): cocotb.log.error("[TEST] wrong")
