// Activity of riscv_soc with nothing to do (chip_idle.sh):  sim_idle <stop|spin> <out.vcd> [cycles]
//   stop  run = 0: the core in reset, as the firmware leaves it between inferences
//   spin  the core running one jump to itself, as a program that has ended
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include "Vriscv_soc.h"
#include "Vriscv_soc__Dpi.h"
#include "verilated_vcd_c.h"
static long acc[4]; static bool dump;
void sram_access(int kind) { if (dump) acc[kind]++; }
static Vriscv_soc *d; static VerilatedVcdC *v; static vluint64_t vt; static long cyc;
static void core() {
    d->core_clk_i = 1; if (cyc % 4 == 0) d->wb_clk_i = 1; if (cyc % 4 == 2) d->wb_clk_i = 0;
    d->eval(); if (dump) v->dump(vt); vt += dump ? 5 : 0;
    d->core_clk_i = 0; d->eval(); if (dump) v->dump(vt); vt += dump ? 5 : 0;
    cyc++;
}
static void bus(unsigned a, unsigned x) {
    while (cyc % 4 != 1) core();
    d->wbs_adr_i = 0x30000000u + a; d->wbs_dat_i = x; d->wbs_we_i = d->wbs_stb_i = d->wbs_cyc_i = 1;
    while (!d->wbs_ack_o) for (int i = 0; i < 4; i++) core();
    d->wbs_stb_i = d->wbs_cyc_i = 0; for (int i = 0; i < 4; i++) core();
}
int main(int, char **a) {
    Verilated::traceEverOn(true); d = new Vriscv_soc; v = new VerilatedVcdC; d->trace(v, 99);
    d->wbs_sel_i = 15; d->wb_rst_i = 1; for (int i = 0; i < 40; i++) core(); d->wb_rst_i = 0; for (int i = 0; i < 40; i++) core();
    for (int i = 0; i < 16; i++) bus(0x10000 + 4 * i, 0x0000006f);   // j .
    bus(0, 1); for (int i = 0; i < 200; i++) core();
    unsigned pc = d->la_data_out[0]; bool on = pc < 16;
    if (!strcmp(a[1], "stop")) bus(0, 0);
    for (int i = 0; i < 400; i++) core();
    long n = a[3] ? atol(a[3]) : 400; v->open(a[2]); dump = true; for (long i = 0; i < n; i++) core();
    dump = false; v->close();
    printf("%s: cycles %ld dmem_rd %ld dmem_wr %ld imem_rd %ld; ran %d\n", a[1], n, acc[0], acc[1], acc[2], on);
    return !on;
}
