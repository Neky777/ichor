// Offscreen check. Link with MetalGrid.mm, libichor.a and METAL_LINK.
#import "MetalGrid.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

struct Pixel { uint8_t b, g, r, a; };

int main() {
    @autoreleasepool {
        assert(blood_thread_enter() == 0);
        constexpr unsigned cols = 18;
        uint64_t t = ichor_create(cols, 1, 0);
        assert(t);
        MetalGrid *grid = [[MetalGrid alloc] initWithTerminal:t scale:2];
        const NSUInteger w = grid.tileWidth, h = grid.tileHeight;
        assert([grid resizeWidth:w * cols height:h scale:2]);
        auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                     width:w * cols height:h mipmapped:NO];
        desc.storageMode = MTLStorageModeShared;
        desc.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> image = [grid.device newTextureWithDescriptor:desc];
        const char *line = "\033[?25l\033[97mA\u2764\ufe0e\u2764\ufe0f👩🏽‍💻😀"
                           "\033[38;2;0;255;0;107m😀\033[0;2m😀\033[0;8m😀\033[0;31;41m😀"
                           "\033[0;38;2;0;255;0mA";
        assert(ichor_feed(t, (const uint8_t *)line, strlen(line)));
        auto draw = [&] {
            id<MTLCommandBuffer> command = [grid render:image drawable:nil completion:nil];
            [command waitUntilCompleted];
            assert(command.status == MTLCommandBufferStatusCompleted);
        };
        auto pixels = [&](unsigned col, unsigned span) {
            std::vector<Pixel> data(w * span * h);
            [image getBytes:data.data() bytesPerRow:w * span * sizeof(Pixel)
                 fromRegion:MTLRegionMake2D(col * w, 0, w * span, h) mipmapLevel:0];
            return data;
        };
        draw();
        for (unsigned col : {0, 1, 16}) {
            unsigned ink = 0;
            for (auto p : pixels(col, 1)) {
                assert(p.a == 255 && p.r == p.b && p.r == (col == 16 ? 0 : p.g));
                ink += p.g > 0;
            }
            assert(ink);
        }
        unsigned red = 0, joined = 0, yellow = 0, partial = 0;
        for (auto p : pixels(2, 2)) red += p.r > p.g + 60 && p.r > p.b + 60;
        for (auto p : pixels(4, 2)) joined += std::abs(p.r - p.b) > 30;
        auto black = pixels(6, 2), white = pixels(8, 2), dim = pixels(10, 2);
        for (size_t i = 0; i < black.size(); ++i) {
            auto p = black[i], q = white[i];
            yellow += p.r > p.b + 60 && p.g > p.b + 30;
            // Changing the background adds the same uncovered fraction to each channel.
            int delta = q.r - p.r;
            assert(p.a == 255 && q.a == 255 && delta >= 0);
            assert(std::abs(q.g - p.g - delta) <= 1 && std::abs(q.b - p.b - delta) <= 1);
            assert(std::abs(dim[i].r - 0.56 * p.r) <= 1);
            partial += delta > 0 && delta < 255;
        }
        assert(red && joined && yellow && partial);
        for (auto p : pixels(12, 2)) assert(!p.r && !p.g && !p.b);
        for (auto p : pixels(14, 2)) assert(p.r == 236 && p.g == 105 && p.b == 115);
        grid.selection = NSMakeRange(12, 4);
        draw();
        for (auto p : pixels(12, 4)) assert(p.r == 69 && p.g == 69 && p.b == 69);
        printf("Metal pixels: heart=%u ZWJ=%u smile=%u partial=%u, masks and conceal OK\n",
               red, joined, yellow, partial);
        grid.selection = NSMakeRange(NSNotFound, 0);
        const char *theme = "\033[0m\033[2J\033[H.\033[48;2;0;0;0m \033[0m";
        assert(ichor_feed(t, (const uint8_t *)theme, strlen(theme)));
        draw();
        grid.projectColor = ^uint32_t(uint32_t code, uint32_t rgb, BOOL background) {
            return !code && background ? 0x123456u : rgb;
        };
        draw();
        auto dot = pixels(0, 1);
        assert(dot.front().r == 0x12 && dot.front().g == 0x34 && dot.front().b == 0x56);
        for (auto p : pixels(1, 1)) assert(!p.r && !p.g && !p.b);
        for (auto p : pixels(2, cols-2)) assert(p.r == 0x12 && p.g == 0x34 && p.b == 0x56);
        grid.projectColor = nil;
        draw();
        for (auto p : pixels(2, cols-2)) assert(!p.r && !p.g && !p.b);
        assert(ichor_destroy(t));
        blood_thread_leave();
    }
}
