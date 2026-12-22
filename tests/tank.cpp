// Exercise only the Pocket-facing pins. No access to Verilator internals.
#include <cstdio>

#include "Vmatter.h"
#include "sdram.h"

// FNV-1a over RGB pixels and I2S words from the display pins.
struct Digest {
    uint64_t value = 14695981039346656037ULL;
    int count = 0;
    void add(uint32_t word) {
        value = (value ^ word) * 1099511628211ULL;
        ++count;
    }
};

// Select Whirlpool, start the showcase, then orbit the rising jet in slow motion.
static int whirlpool(int frame) {
    constexpr int select = 1 << 14, start = 1 << 15, Y = 128, A = 16, right = 8;
    if (frame == 2 || frame == 5 || frame == 8) return select;
    if (frame == 17) return Y;
    if (frame == 151 || frame == 355) return start;
    if (frame >= 161 && frame < 334) return A | (frame >= 180 && frame < 275 ? right : 0);
    return 0;
}

static void replay(bool long_run, int latency, uint64_t rgb, uint64_t i2s) {
    const int count = long_run ? 415 : 32;
    Vmatter d;
    SDRAM memory;
    memory.latency = latency;
    Digest video, audio;
    int prior_page = -1;
    int phase = 0, frames = 0, pixels = 0;
    int channel = -1, time = 0, bits = 0;
    uint16_t sample = 0;
    d.keys = d.pix = d.reset_n = 0;
    for (int cycle = 0; cycle < (count + 8) * 1237500 && frames < count; ++cycle) {
        d.clk = 0;
        d.eval();
        d.reset_n = cycle > 500;
        phase += 24576;  // 12.288 MHz pixel clock, 74.25 MHz system clock
        bool edge = phase >= 74250;
        if (edge) {
            phase -= 74250;
            d.pix = !d.pix;
        }
        d.clk = 1;
        d.eval();
        memory.step(d);
        if (!edge || !d.pix || !d.reset_n) continue;

        if (channel != d.lrck) {
            if (frames && bits == 16) audio.add(sample);
            channel = d.lrck;
            time = bits = sample = 0;
        }
        if (++time % 4 == 1 && time >= 5 && bits < 16) {
            sample = (sample << 1) | d.dac;
            ++bits;
        }
        if (d.de) {
            // Check the SDRAM page at the first pixel of each refresh.
            if (pixels == 0) {
                assert(memory.page >= 0);
                if (frames) assert(memory.page == (prior_page + 1) % 3);
                prior_page = memory.page;
            }
            video.add(d.rgb);
            ++pixels;
        }
        if (d.vs && pixels) {
            assert(pixels == 448 * 392);
            pixels = 0;
            d.keys = long_run ? whirlpool(frames) : (frames == 5 ? 128 : 0);
            ++frames;
        }
    }
    printf("%s, latency %d, %d frames, %d pixels, %d audio words\n",
           long_run ? "Whirlpool" : "Surf", latency, frames, video.count, audio.count);
    printf("RGB %016llx  I2S %016llx\n", (unsigned long long)video.value,
           (unsigned long long)audio.value);
    fflush(stdout);
    assert(frames == count && audio.count == (count - 1) * 1600);
    assert(video.value == rgb && audio.value == i2s);
}

int main(int argc, char **) {
    replay(false, 3, 0x67cf16288751100dULL, 0x462b9a09e8d468fcULL);
    if (argc > 1) {
        // Retraining delays the first visible frame by one refresh. Both
        // corrected taps reproduce the same Surf video and sound.
        for (int latency : {2, 4})
            replay(false, latency, 0x0e1e6ca428ad7f3bULL, 0x69fb0c48f511c48aULL);
        replay(true, 3, 0x1e2a57e2fad95817ULL, 0x65e7e91a85bf3411ULL);
    }
}
