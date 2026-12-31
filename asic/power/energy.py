"""Energy per inference: standard cells from OpenSTA (power_<run>.txt, sampled
activity at 10ns per cycle, so 1mW = 10pJ per cycle), SRAM from exact access
counts (<run>.txt) and the vendor's energy per access.
    python3 energy.py accel cpu cpu_tuned"""
import re, sys
o = __file__.rsplit('/', 1)[0] + '/../../build/power/'
# pJ per CLKin edge from the vendor's liberty; an access has two edges.
lib = open(o + 'CF_SRAM_1024x32_tt_180V_25C.lib').read()
edge = lambda w: float(re.search(w + r' Mode \*/.*?values \(\\\s*"([\d.]+)', lib, re.S)[1])
RD, WR, SB = 2 * edge('Read'), 2 * edge('Write'), 2 * edge('Standby')
print(f'SRAM pJ: read {RD:.1f}, write {WR:.1f}, idle cycle {SB:.2f}')
for run in sys.argv[1:]:
    MACROS = 17 if run.endswith('64') else 16    # 20 SRAMs without ACCEL or before 2026-12-27
    MACS = 3_892_080 if run.startswith('vww') else 2_619_724
    c = {k: int(v) for k, v in re.findall(r'(\w+) (\d+)', open(o + run + '.txt').read())}
    n = c['cycles']; pw = open(o + f'power_{run}.txt').read(); e = {}
    leak = 0
    for g in ('Sequential', 'Combinational', 'Clock', 'Macro'):
        v = [float(x) for x in re.search(g + r'\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)', pw).groups()]
        leak += v[2]
        if g != 'Macro': e[g] = (v[0] + v[1]) * 1e4 * n / 1e6       # uJ
        else: sta = (v[0] + v[1]) * 1e4 * n / 1e6
    e['Program SRAM'] = c['imem_rd'] * RD / 1e6
    e['Data SRAM'] = (c['dmem_rd'] * RD + c['dmem_wr'] * WR) / 1e6
    e['SRAM idle'] = (MACROS * n - c['imem_rd'] - c['dmem_rd'] - c['dmem_wr']) * SB / 1e6
    t = sum(e.values()); sram = e['Program SRAM'] + e['Data SRAM'] + e['SRAM idle']
    print(f'\n{run}: {n} cycles, {t:.2f} uJ, {t / n * 1e6:.0f} pJ/cycle; leakage {leak * 1e6:.2f} uW'
          f'; SRAM by OpenSTA from the samples {sta:.2f} uJ, by counts {sram:.2f}')
    for k, v in e.items(): print(f'  {k:14s} {v:9.3f} uJ {100 * v / t:5.1f}%')
    for f in (71.5, 125): print(f'  {f} MHz: {t / n * 1e6 * f / 1e3:.1f} mW, {n / f / 1e3:.2f} ms')
    print(f'  {2 * MACS / t / 1e6:.4f} TOPS/W (1 MAC = 2 ops), {t * 1e6 / MACS:.1f} pJ per MAC')
