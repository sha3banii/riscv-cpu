// Runs tb_kws_accel and writes the windows it marks (vcd_on) to the VCD named
// by the first argument, joined without gaps: 10 time units per clock cycle.
#include <cstdio>
#include <memory>
#include "Vtb_kws_accel.h"
#include "Vtb_kws_accel__Dpi.h"
#include "verilated_vcd_c.h"
static bool on; static vluint64_t last, vt;
void vcd_on(svBit b) { on = b; }
int main(int c, char **a) {
    VerilatedContext x; x.commandArgs(c, a); x.traceEverOn(true);
    Vtb_kws_accel d(&x); VerilatedVcdC v; d.trace(&v, 99); v.open(a[1]);
    while (!x.gotFinish()) {
        d.eval();
        if (on && x.time() % 5000 == 0) { v.dump(vt); vt += 5; }     // both clock edges
        if (!d.eventsPending()) break;
        x.time(d.nextTimeSlot());
    }
    v.close(); d.final(); printf("vcd cycles %ld\n", (long)(vt / 10));
}
