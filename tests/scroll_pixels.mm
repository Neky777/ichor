// Compare a long-lived Metal reader with a fresh full snapshot of the same
// terminal. Both draws finish offscreen. No window, display link or PTY.
#import "MetalGrid.h"
#include <cassert>
#include <cstdio>
#include <string>
#include <vector>

@interface MetalGrid (GlyphTest)
- (uint32_t)glyph:(ichor_IchorCell)c width:(uint32_t)width row:(uint32_t)row x:(uint32_t)x;
@end

@interface FailingGrid : MetalGrid
@property BOOL failNextGlyph;
@end
@implementation FailingGrid
- (uint32_t)glyph:(ichor_IchorCell)c width:(uint32_t)width row:(uint32_t)row x:(uint32_t)x {
    if (self.failNextGlyph) { self.failNextGlyph = NO; return 0; }
    return [super glyph:c width:width row:row x:x];
}
@end

int main() {
    @autoreleasepool {
        assert(blood_thread_enter() == 0);
        constexpr unsigned cols = 24, rows = 7;
        const auto t = ichor_create(cols, rows, 11);
        auto makeGrid = [&] {
            MetalGrid *g = [[MetalGrid alloc] initWithTerminal:t scale:2];
            assert(g && [g resizeWidth:g.tileWidth * cols height:g.tileHeight * rows scale:2]);
            return g;
        };
        FailingGrid *grid = [[FailingGrid alloc] initWithTerminal:t scale:2];
        assert([grid resizeWidth:grid.tileWidth * cols height:grid.tileHeight * rows scale:2]);
        const auto w = cols * grid.tileWidth, h = rows * grid.tileHeight;
        auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                       width:w height:h mipmapped:NO];
        desc.storageMode = MTLStorageModeShared;
        desc.usage = MTLTextureUsageRenderTarget;
        auto image = [grid.device newTextureWithDescriptor:desc];
        auto pixels = [&](MetalGrid *g) {
            auto command = [g render:image drawable:nil completion:nil];
            [command waitUntilCompleted];
            assert(command.status == MTLCommandBufferStatusCompleted);
            std::vector<uint32_t> data(w * h);
            [image getBytes:data.data() bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
            return data;
        };
        auto feed = [&](const std::string &s) {
            assert(ichor_feed(t, reinterpret_cast<const uint8_t *>(s.data()), s.size()));
        };
        unsigned checked = 0;
        auto check = [&](unsigned offset) {
            @autoreleasepool {
                MetalGrid *fresh = makeGrid();
                grid.historyOffset = fresh.historyOffset = offset;
                fresh.inactiveCursor = grid.inactiveCursor;
                fresh.selection = grid.selection;
                assert(pixels(grid) == pixels(fresh));
                ++checked;
            }
        };
        for (unsigned i = 0; i < 26; ++i) {
            feed("\033[3" + std::to_string(i % 7 + 1) + "m" + std::to_string(i)
                + "  東京 · ё̂  👩🏽‍💻\033[0m\r\n");
            grid.inactiveCursor = i % 2;
            check(0);
        }
        for (unsigned offset : {1, 3, 5, 2, 11, 9, 8, 7, 1, 0}) {
            grid.selection = NSMakeRange(2 * cols + 3, cols + 1);
            check(offset);
            grid.selection = NSMakeRange(0, 0);
            check(offset);
        }
        feed("\033[?25l\033[3;6r\033[4;1H\033[2L\033[r");
        check(0);
        feed("\033[5;1H\033[41m\033[2K\033[0m");
        check(3);
        feed("\033[7;1Hnew\r\n");
        check(4); // the same anchor while live output advances
        check(0);
        feed("\033[?1049halt\r\nnew screen");
        check(0);
        feed("\033[?1049l\033[?25h");
        check(0);
        feed("\033creset");
        check(0);
        feed("\r\nπ\r\nΩ");
        grid.failNextGlyph = YES;
        assert(![grid render:image drawable:nil completion:nil]);
        assert(!grid.failNextGlyph && [grid hasLiveChanges]);
        check(0);
        assert(![grid hasLiveChanges]);
        assert(ichor_destroy(t));
        blood_thread_leave();
        printf("PASS: %u incremental frames match full Metal redraws\n", checked);
    }
}
