// One sample per display refresh. Exercise real 45-second intervals without
// stepping the particle and SDRAM clocks 3.3 billion times.
#include <cassert>
#include <cstdio>

#include "Vplayback.h"

int main() {
    Vplayback d;
    const int right = 8, up = 1, L = 256, R = 512, X = 64, Y = 128, start = 32768, select = 16384;
    const int A = 16;
    int steps = 0;
    d.old = 0;
    d.page_current = 1;
    auto tick = [&](int keys = 0) {
        d.keys = keys;
        d.tick = 1;
        d.clk = 0;
        d.eval();
        bool cut = d.cut;
        if (!d.reset && d.step) ++steps;
        d.clk = 1;
        d.eval();
        d.old = keys;
        return cut;
    };
    auto reset = [&]() {
        d.reset = 1;
        tick();
        d.reset = 0;
        d.page_current = 1;
    };
    auto wait = [&](int n, int keys = 0) {
        while (n-- > 0) tick(keys);
    };
    reset();
    wait(2699);
    assert(!d.automatic0);
    tick();
    assert(d.automatic0 && d.auto_tool && d.auto_flight);
    tick(X);
    assert(d.automatic0 && d.raw);
    tick();
    tick(X);
    assert(d.automatic0 && !d.raw);
    tick(right);
    assert(!d.automatic0 && !d.guard0);
    wait(2800, right);
    assert(!d.automatic0);
    tick(start | right);
    wait(3100, right);
    assert(d.paused && !d.automatic0);
    tick(start | right);
    assert(!d.paused && d.guard0);
    wait(12, right);
    assert(d.guard0);
    tick();
    assert(!d.guard0);
    tick(start);
    wait(3400);
    assert(d.paused && !d.automatic0);
    tick(Y);
    assert(!d.paused && d.automatic0);
    tick();
    tick(Y);
    assert(!d.automatic0);
    puts("PASS idle showcase, pause, X inspection and manual takeover");

    reset();
    assert(d.buoyant);
    tick(R | X);
    assert(!d.raw && !d.buoyant);
    wait(12, R | X);
    assert(!d.buoyant);
    tick(R);
    tick(R | X);
    assert(!d.raw && d.buoyant);
    tick();
    tick(X);
    assert(d.raw && d.buoyant);
    puts("PASS marble mass latch and independent particle view");

    reset();
    tick(start);
    tick(R);
    tick(R | X);
    assert(d.paused && !d.raw && !d.buoyant);
    wait(12, R | X);
    assert(!d.raw && !d.buoyant && d.weight_only);
    tick(R);
    tick(R | X);
    assert(d.buoyant && !d.raw && d.weight_only);
    tick(start | R | right);
    assert(!d.paused && d.weight_only && d.guard0);
    wait(6, R);
    assert(d.weight_only);
    tick();
    assert(!d.weight_only);
    tick(start);
    tick(X);
    assert(d.raw && d.buoyant);
    tick(R);
    tick(R | X | start);
    assert(!d.paused && d.weight_only && d.raw && !d.buoyant);
    tick();
    tick(R | X);
    assert(!d.weight_only && d.raw && d.buoyant);
    puts("PASS paused weight change, resume guard and live grab");

    reset();
    tick(A);
    tick(start | A);
    wait(20, A);
    assert(d.paused && steps == 0 && !d.slow);
    tick();
    wait(8, A);
    wait(16);
    assert(steps == 1 && !d.slow);
    wait(12, A | right);
    assert(steps == 2);
    int at = d.yaw;
    for (int i = 0; i < 60; ++i) {
        tick(A | right);
        assert(d.slow && steps == 3 + i / 4);
    }
    assert(d.yaw == (at + 180) % 512);
    wait(8);
    assert(!d.slow && d.paused && steps == 17);
    tick(start);
    assert(!d.paused);
    puts("PASS single step, 15 Hz hold, 60 Hz orbit and release");

    reset();
    int before = d.yaw;
    tick(L | right | up);
    assert(d.yaw == before);
    wait(5, L | right | up);
    assert(d.yaw == before + 10 && d.pitch == 37);
    tick(right | up);
    assert(d.guard0);
    wait(4, right | up);
    assert(d.yaw == before + 18 && d.pitch == 39);
    wait(9, right | up);
    assert(d.yaw == before + 18);
    tick();
    tick(R | right);
    tick(right);
    assert(d.guard0);
    tick();
    wait(350, L | up);
    assert(d.pitch == 95);
    wait(350, L | 2);
    assert(d.pitch == 25);
    puts("PASS eased yaw and pitch, release coast, shoulder guard, elevation limits");

    reset();
    tick(select | right);
    tick(right);
    assert(d.light == 3 && d.guard0);
    tick(right);
    assert(d.light == 2);
    const bool cut = tick(right);
    assert(cut && d.scene == 1 && d.light == 1);
    d.page_current = 0;
    wait(6, right);
    assert(d.light == 0 && d.guard0);
    d.page_current = 1;
    for (int i = 1; i <= 4; i++) {
        tick(right);
        assert(d.light == i);
    }
    tick();
    assert(!d.guard0);
    wait(30, select | right);
    assert(d.guard0);
    wait(9, right);
    assert(d.scene == 1 && d.light == 4);
    tick();
    tick(select);
    tick();
    tick(select);
    tick();
    wait(10);
    assert(d.scene == 2 && d.pitch == 69 && d.yaw == 455);
    puts("PASS scene guard, delayed first page, restart and queued scene changes");

    for (int i = 0; i < 5; i++) {
        reset();
        for (int k = 0; k < i; k++) {
            tick(select);
            wait(12);
        }
        tick(Y);
        int jet = 0, fly = 0, cuts = 0;
        for (int t = 0; t < 650; t++) {
            assert(d.automatic0);
            if (i == 3) {
                int beat = t % 480;
                bool pump = (beat >= 74 && beat < 170) || (beat >= 322 && beat < 406);
                bool reverse = beat >= 201 && beat < 203;
                assert(d.auto_tool == (pump || reverse));
                assert(!d.auto_flight && d.pitch >= 34 && d.pitch <= 69);
            }
            jet += d.auto_tool;
            fly += d.auto_flight;
            cuts += tick();
        }
        assert(cuts == (i == 1 || i == 2));
        assert(jet > 0 && (i == 3 || fly > 0));
        if (i == 0) assert(jet == 650 && fly == 650);
        if (i == 4) assert(jet == 136);
        printf("PASS scene %d, 650 refreshes, tool %d, flight %d, rebuilds %d\n", d.scene,
               jet, fly, cuts);
    }
    reset();
    tick(select);
    wait(12);
    tick(Y);
    wait(480);
    assert(d.light == 3);
    tick(right);
    assert(!d.automatic0 && d.light == 4);
    for (int i = 0; i < 10; i++) {
        const bool rebuilt = tick();
        assert(!rebuilt);
    }
    puts("PASS taking over a pending automatic rebuild");
}
