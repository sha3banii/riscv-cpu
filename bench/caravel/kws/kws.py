# Keyword spotting on the whole chip: Caravel's management core runs run_program.c, which
# loads the program (bench/kws_accel, SELFTEST) and the network into our memories over Wishbone, starts our core
# and, once it has stopped, prints the cycle count and the result words over the UART:
# the number of wrong outputs and the number of inputs classified.
import cocotb
from caravel_cocotb.caravel_interfaces import test_configure, report_test, UART

@cocotb.test()
@report_test
async def kws(dut):
    env = await test_configure(dut, timeout_cycles=20_000_000)
    uart = UART(env)
    await env.wait_mgmt_gpio(1)            # firmware: program loaded and verified
    cocotb.log.info("[TEST] program loaded; waiting for the result")
    line1 = await uart.get_line()
    line2 = await uart.get_line()
    cocotb.log.info(f"[TEST] UART: '{line1}' / '{line2}'")
    # The program writes two result words; the other four are uninitialised memory (X, printed as "0x").
    wrong, inputs = [int(w, 16) for w in line2.split(":")[1].split()[:2]]
    if "program done" not in line1 or wrong != 0 or not 1 <= inputs <= 4:
        cocotb.log.error(f"[TEST] status '{line1}', {wrong} outputs wrong, {inputs} inputs")
    else:
        cocotb.log.info(f"[TEST] {inputs} inputs classified, 0 outputs wrong, cycles {line1.split('cycles')[1]}")
