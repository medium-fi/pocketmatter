#pragma once

#include <array>
#include <cassert>
#include <cstdint>
#include <vector>

// The core uses three pages of bank zero, burst length 8 and CAS latency 3.
struct SDRAM {
    std::vector<uint16_t> words = std::vector<uint16_t>(3 * 262144);
    std::array<int, 8> reads{};
    int page = -1;
    int row = -1, address = 0, beat = 0, tick = 0, last_refresh = 0;
    bool prev = false;

    SDRAM() { reads.fill(-1); }

    // Inject faults after decoding row and column, on both writes and reads.
    int stuck_low = 0, stuck_high = 0, latency = 3;
    int physical(int addr) const { return (addr & ~stuck_low) | stuck_high; }

    template <class Device>
    void step(Device &d) {
        const bool rising = d.sdclk && !prev;
        prev = d.sdclk;
        if (!rising || !d.cke) return;

        ++tick;
        int &data = reads[tick % 8];
        assert(data < 0 || !d.oe);
        d.din = data < 0 ? 0xdead : data;
        data = -1;
        if (last_refresh) assert(tick - last_refresh < 290);

        switch (d.cmd) {
            case 0:
                assert(d.ba == 2 || d.addr == 0x33);
                break;  // mode
            case 1:
                assert(row < 0);
                last_refresh = tick;
                break;
            case 2:
                row = -1;
                break;
            case 3:
                assert(row < 0 && !d.ba);
                row = d.addr;
                break;
            case 4:  // write
            case 5:  // read
                assert(row >= 0 && !beat && !d.dqm && !(d.addr & 7));
                address = (row << 10) | (d.addr & 1023);
                if (d.cmd == 5 && !(address & 0x3ffff)) page = address >> 18;
                beat = d.cmd == 4 ? 8 : -8;
                if (d.addr & 1024) row = -1;  // auto-precharge
                break;
            case 7:
                break;
            default:
                assert(false);
        }
        assert(bool(d.oe) == (beat > 0));
        if (beat > 0) {
            words.at(physical(address++)) = d.dout;
            --beat;
        } else if (beat < 0) {
            reads[(tick + latency) % 8] = words.at(physical(address++));
            ++beat;
        }
    }
};
