// All timings are microseconds. Offscreen rendering excludes presentation and input latency.
#import "MetalGrid.h"
#include <cassert>
#include <ctime>
#include <algorithm>
#include <string>
#include <vector>
#include <cstdio>

static double us(clockid_t id = CLOCK_THREAD_CPUTIME_ID) {
    return clock_gettime_nsec_np(id) / 1000.;
}
int main() {
    @autoreleasepool {
        assert(blood_thread_enter() == 0);
        constexpr unsigned cols = 120, rows = 36;
        auto t = ichor_create(cols, rows, 1000);
        auto device = MTLCreateSystemDefaultDevice();
        auto start = device.currentAllocatedSize;
        MetalGrid *grid = [[MetalGrid alloc] initWithTerminal:t scale:2];
        auto w = grid.tileWidth * cols, h = grid.tileHeight * rows;
        assert([grid resizeWidth:w height:h scale:2]);
        auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        desc.storageMode = MTLStorageModeShared;
        desc.usage = MTLTextureUsageRenderTarget;
        auto image = [device newTextureWithDescriptor:desc];
        assert(image);
        printf("device=%s %lux%lu target=%lu\n", device.name.UTF8String, w, h, image.allocatedSize);
        std::string line = "\033[36m│\033[0m worker  Принято задание · build/graphics.o    京都  \033[32m✓\033[0m  \033[90m━━━━━━━━━━━━━\033[0m       progress: 0123456789\033[0m\r\n";
        std::string setup = "\033[H";
        for (unsigned y = 1; y < rows; ++y) setup += line;
        auto feed = [&](std::string const& s) { assert(ichor_feed(t,(const uint8_t *)s.data(),s.size())); };
        feed(setup);
        auto sample = [&](const char *label, const std::string &a, const std::string &b) {
            std::vector<double> feedSamples, submit, gpu, wall, cpu;
            double process = 0;
            for (int i = -20; i < 300; ++i) @autoreleasepool {
                if (i == 0) process = us(CLOCK_PROCESS_CPUTIME_ID);
                auto t0 = us(CLOCK_MONOTONIC_RAW), c0 = us();
                feed(i%2 ? a : b);
                auto c1 = us();
                auto command = [grid render:image drawable:nil completion:nil];
                auto c2 = us();
                [command waitUntilCompleted];
                assert(command.status == MTLCommandBufferStatusCompleted);
                auto c3 = us(), t3 = us(CLOCK_MONOTONIC_RAW);
                if (i < 0) continue;
                feedSamples.push_back(c1-c0);
                submit.push_back(c2-c1);
                gpu.push_back((command.GPUEndTime-command.GPUStartTime)*1e6);
                cpu.push_back(c3-c0);
                wall.push_back(t3-t0);
            }
            const double mean = (us(CLOCK_PROCESS_CPUTIME_ID) - process) / 300.;
            auto p = [](std::vector<double>& samples, int percentile = 50) {
                std::sort(samples.begin(), samples.end());
                return samples[samples.size() * percentile / 100];
            };
            const auto excluded = start + image.allocatedSize;
            const auto used = device.currentAllocatedSize;
            printf("%-14s feed=%.2f render=%.2f p95=%.2f gpu=%.2f cpu=%.2f wall=%.2f proc=%.2f memory=%lu\n",
                   label, p(feedSamples), p(submit), p(submit, 95), p(gpu), p(cpu), p(wall), mean,
                   used > excluded ? used - excluded : 0UL);
        };
        sample("cursor","\033[36;3H","\033[36;8H");
        sample("progress","\r\033[2K\033[33mCompiling\033[0m  worker_001.mm  20%", "\r\033[2K\033[33mCompiling\033[0m  worker_002.mm  21%");
        sample("scroll",line,line);
        sample("repaint",setup,setup);
        grid.historyOffset = 10;
        sample("history",line,line);
        assert(ichor_destroy(t));
        blood_thread_leave();
    }
}
