// Check the boot diagnostic through the public ports of the memory controller.
#include <cstdio>

#include "Vstore.h"
#include "sdram.h"

static void boot(int low, int high, int latency) {
    Vstore d;
    SDRAM ram;
    // A forced high address line can alias a page into the unused fourth slot.
    if (high) ram.words.resize(4 * 262144);
    ram.stuck_low = low;
    ram.stuck_high = high;
    ram.latency = latency;
    d.pix = d.we = d.line = d.din = 0;
    int cycles = 0;
    do {
        d.reset = cycles < 4;
        d.clk = 0;
        d.eval();
        d.clk = 1;
        d.eval();
        ram.step(d);
        ++cycles;
        assert(cycles < 300000);
    } while (!d.ready);

    int tap = d.detail >> 60;
    if (low || high) {
        assert(d.flags == 9 && d.errors && tap == 0);  // retry and persistent MEM
    } else if (latency != 3) {
        assert(d.flags == 8 && d.errors && tap == (latency == 2 ? 1 : 2));
    } else {
        assert(!d.flags && !d.errors && !tap && cycles < 95000);
    }
}

int main() {
    boot(0, 0, 3);
    boot(0, 0, 2);
    boot(0, 0, 4);
    // Each block has 64 words. Test all 14 bits of the block address.
    for (int bit = 6; bit < 20; ++bit) {
        boot(1 << bit, 0, 3);
        boot(0, 1 << bit, 3);
    }
    puts("PASS normal startup, early and late read recovery, 28 address faults");
}
