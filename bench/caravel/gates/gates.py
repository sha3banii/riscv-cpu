# The whole chip, for its gates (GL=1) but also for the source: see gates.c. Every value the program reports is checked.
import os
import cocotb
from cocotb.triggers import RisingEdge
from caravel_cocotb.caravel_interfaces import test_configure, report_test
M32 = 0xFFFFFFFF
SMOKE = [5050, 1234 * 5678, 1000000 // 7, -2 & M32, 0x40000000, M32]      # as soc_smoke.py
HERE = os.path.dirname(os.path.abspath(__file__))

def srams(w):
    """Our memories: the program's, then the 16 data banks."""
    if os.environ.get("GL"): return [getattr(w, f"sram_{n}") for n in ["i", *range(16)]]     # names from gl_netlists.py
    core = w.u_soc.u_core
    return [core.u_imem.g_instr_sram.u_banks.g_bank[0].u_macro] + \
        [core.gen_dmem_sram.u_dmem.u_banks.g_bank[b].u_macro for b in range(16)]

def load(macro, *bank):
    """The program into our SRAMs: two words side by side are in an even bank and the odd one after it (rtl/sram_banks.sv)."""
    image = lambda f: [int(l, 16) for l in open(f"{HERE}/{f}") if l.strip()]
    imem, dmem = image("imem.hex"), image("dmem.hex")
    for i, v in enumerate(imem): macro.mem[i].value = v
    for i, v in enumerate(dmem): bank[(i >> 11) * 2 | i & 1].mem[i >> 1 & 1023].value = v
    return [imem[0], dmem[0], dmem[0x801]]

@cocotb.test()
@report_test
async def gates(dut):
    env = await test_configure(dut, timeout_cycles=400_000)
    w = dut.uut.chip_core.mprj
    macros = srams(w)
    for m in macros: m.mem[1023]                 # all there?
    async def report(what, want):
        while True:
            await RisingEdge(w.wbs_ack_o)
            if w.wbs_we_i.value == 1 and w.wbs_adr_i.value.integer == 0x30000010: break
        got = w.wbs_dat_i.value.integer
        ok = want(got) if callable(want) else got == want
        (cocotb.log.info if ok else cocotb.log.error)(f"[TEST] {what}: {got:#x} {'ok' if ok else 'WRONG'}")
    await report("difference after loading", 0)
    await report("status (running, done)", 3)
    await report("cycles", lambda c: 300 < c < 600)
    for k, v in enumerate(SMOKE): await report(f"result {k}", v)
    await report("ready for the program", 0x4C4F4144)
    for k, v in enumerate(load(*macros)): await report(f"program word {k}", v)
    await report("keyword spotting: status", 3)
    await report("cycles", lambda c: 50_000 < c < 65_000)
    await report("wrong outputs", 0)
    await report("inferences", 1)
