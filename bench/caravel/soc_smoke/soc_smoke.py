# Full-chip test: Caravel's management core runs run_program.c, which loads
# soc_smoke.S into our core over Wishbone, runs it, and prints the result
# words over the UART.
import cocotb
from caravel_cocotb.caravel_interfaces import test_configure, report_test, UART

M32 = 0xFFFFFFFF
EXPECTED = [
    sum(range(1, 101)),                    # loop
    1234 * 5678,                           # mul
    1000000 // 7,                          # divu
    (-100 - 7 * int(-100 / 7)) & M32,      # rem (truncating): -2
    ((-(2**31) * -(2**31)) >> 32) & M32,   # mulh(-2^31, -2^31)
    M32,                                   # div by zero
]

@cocotb.test()
@report_test
async def soc_smoke(dut):
    env = await test_configure(dut, timeout_cycles=6_000_000)
    uart = UART(env)
    await env.wait_mgmt_gpio(1)            # firmware: program loaded and verified
    cocotb.log.info("[TEST] program loaded; waiting for the result")
    line1 = await uart.get_line()
    line2 = await uart.get_line()
    cocotb.log.info(f"[TEST] UART: '{line1}' / '{line2}'")
    if "program done" not in line1:
        cocotb.log.error(f"[TEST] unexpected status line '{line1}'")
    words = [int(w, 16) for w in line2.split(":")[1].split()]
    for k, (got, want) in enumerate(zip(words, EXPECTED)):
        if got != want:
            cocotb.log.error(f"[TEST] result word {k}: got {got:#010x}, want {want:#010x}")
        else:
            cocotb.log.info(f"[TEST] result word {k} = {got:#010x} OK")
