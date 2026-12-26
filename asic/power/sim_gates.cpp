// Runs one keyword-spotting inference on riscv_soc (gates or RTL), loaded over
// Wishbone, and writes a VCD of WINDOWS windows of WLEN core cycles spread
// evenly over the inference, joined without gaps, so that the VCD's mean
// activity estimates the whole inference's. Also counts SRAM accesses.
//   sim_gates <imem.hex> <dmem.hex> <pc of infer_entry, hex> <cycles> <out.vcd> [windows] [wlen]
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>
#include <vector>
#include "Vriscv_soc.h"
#include "Vriscv_soc__Dpi.h"
#include "verilated_vcd_c.h"
static long acc[4]; static bool counting;
void sram_access(int kind) { if (counting) acc[kind]++; }
static Vriscv_soc *d; static VerilatedVcdC *v; static bool dump; static vluint64_t vt; static long cyc;
static void core() {
    // The bus clock runs too, unrelated in reality; here at a quarter rate.
    d->core_clk_i = 1; if (cyc % 4 == 0) d->wb_clk_i = 1; if (cyc % 4 == 2) d->wb_clk_i = 0;
    d->eval(); if (dump) v->dump(vt); vt += dump ? 5 : 0;
    d->core_clk_i = 0; d->eval(); if (dump) v->dump(vt); vt += dump ? 5 : 0;
    cyc++;
}
static unsigned bus(bool we, unsigned a, unsigned x) {
    while (cyc % 4 != 1) core();
    d->wbs_adr_i = 0x30000000u + a; d->wbs_dat_i = x; d->wbs_we_i = we; d->wbs_stb_i = d->wbs_cyc_i = 1;
    while (!d->wbs_ack_o) for (int i = 0; i < 4; i++) core();
    unsigned q = d->wbs_dat_o; d->wbs_stb_i = d->wbs_cyc_i = 0; for (int i = 0; i < 4; i++) core();
    return q;
}
static std::vector<unsigned> hex(const char *f) {
    std::ifstream s(f); std::vector<unsigned> r; std::string l; while (s >> l) r.push_back(std::stoul(l, 0, 16)); return r;
}
int main(int c, char **a) {
    Verilated::traceEverOn(true); d = new Vriscv_soc; v = new VerilatedVcdC; d->trace(v, 99);
    auto im = hex(a[1]), dm = hex(a[2]); unsigned pc0 = strtoul(a[3], 0, 16); long len = atol(a[4]);
    long nw = c > 6 ? atol(a[6]) : 40, wl = c > 7 ? atol(a[7]) : 200;
    d->wbs_sel_i = 15; d->wb_rst_i = 1; for (int i = 0; i < 40; i++) core(); d->wb_rst_i = 0; for (int i = 0; i < 40; i++) core();
    for (size_t i = 0; i < im.size(); i++) bus(1, 0x10000 + 4 * i, im[i]);
    for (size_t i = 0; i < dm.size(); i++) bus(1, 0x20000 + 4 * i, dm[i]);
    bus(1, 0, 1);
    while (d->la_data_out[0] != pc0) { core(); if (cyc > 5000000) { puts("infer_entry not reached"); return 1; } }
    long t0 = cyc; counting = true; v->open(a[5]);
    while (!d->done_o) {
        long t = cyc - t0; long k = t * nw / len;          // window k sits in the middle of its slot
        long s = k * len / nw + (len / nw - wl) / 2;
        dump = k < nw && t >= s && t < s + wl;
        core();
        if (t > 3 * len) { puts("no end"); return 1; }
    }
    counting = dump = false; long n = cyc - t0; v->close();
    for (int i = 0; i < 40; i++) core();
    bus(1, 0, 0); unsigned bad = bus(0, 0x2FFC0, 0), tests = bus(0, 0x2FFC4, 0);
    printf("cycles %ld dmem_rd %ld dmem_wr %ld imem_rd %ld wrong %u tests %u vcd_cycles %ld\n",
           n, acc[0], acc[1], acc[2], bad, tests, (long)(vt / 10));
    return bad || tests != 1;
}
