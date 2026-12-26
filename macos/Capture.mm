#import "MetalGrid.h"
#include <algorithm>
#include <vector>
#include <time.h>

static id<MTLTexture> texture(MetalGrid *grid, NSUInteger cols, NSUInteger rows) {
    NSUInteger width = grid.tileWidth * cols, height = grid.tileHeight * rows;
    if (![grid resizeWidth:width height:height scale:2]) return nil;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                    width:width height:height mipmapped:NO];
    d.storageMode = MTLStorageModeShared;
    d.usage = MTLTextureUsageRenderTarget;
    return [grid.device newTextureWithDescriptor:d];
}

static bool draw(MetalGrid *grid, id<MTLTexture> image) {
    id<MTLCommandBuffer> command = [grid render:image drawable:nil completion:nil];
    [command waitUntilCompleted];
    return command.status == MTLCommandBufferStatusCompleted;
}

static bool png(id<MTLTexture> image, const char *path) {
    NSUInteger w = image.width, h = image.height;
    NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w
                pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w * 4 bitsPerPixel:32];
    if (!b) return false;
    [image getBytes:b.bitmapData bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    for (NSUInteger i = 0; i < w*h*4; i += 4) std::swap(b.bitmapData[i], b.bitmapData[i+2]);
    NSData *p = [b representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [p writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
}

static bool input(uint64_t t, const char *s) {
    return ichor_feed(t, (const uint8_t *)s, strlen(s)) != 0;
}

static bool verify(MetalGrid *grid, uint64_t t, id<MTLTexture> image) {
    if (!input(t, "\033[?25l\033[48;2;34;51;68m \033[0mAЖ京é\033[7m \033[0m") || !draw(grid, image)) return false;
    const NSUInteger w = grid.tileWidth, h = grid.tileHeight;
    std::vector<uint32_t> pix(w * h * 8);
    [image getBytes:pix.data() bytesPerRow:w*8*4 fromRegion:MTLRegionMake2D(0,0,w*8,h) mipmapLevel:0];
    if (pix[0] != 0xff223344 || pix[6*w] != 0xffededee || pix[7*w] != 0xff000000) return false;
    for (unsigned x = 1; x <= 5; x++) {
        unsigned ink = 0;
        for (unsigned y = 0; y < h; y++) for (unsigned col = 0; col < w; col++)
            ink += (pix[y * w * 8 + x * w + col] & 0xffffff) != 0;
        if (!ink) return false;
    }
    if (!input(t, "\033[2J\033[H\033[?25h") || !draw(grid, image)) return false;
    [image getBytes:pix.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    if (pix[0] != 0xfff0f0f0) return false;
    // A clean row still changes if its cursor, selection or palette changed.
    if (!input(t, "\033[2;1H") || !draw(grid, image)) return false;
    [image getBytes:pix.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h*2) mipmapLevel:0];
    if (pix[0] != 0xff000000 || pix[w*h] != 0xfff0f0f0) return false;
    grid.selection = NSMakeRange(0,1);
    if (!draw(grid, image)) return false;
    [image getBytes:pix.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    if (pix[0] == 0xff000000) return false;
    grid.selection = NSMakeRange(0,0);
    if (!draw(grid, image)) return false;
    [image getBytes:pix.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
    if (pix[0] != 0xff000000 || !input(t, "\033[H")) return false;
    const char *line = "\033[36m│\033[0m worker  Принято задание · build/graphics.o    京都  \033[32m✓\033[0m  \033[90m━━━━━━━━━━━━━\033[0m\r\n";
    for (int i = 0; i < 31; ++i) if (!input(t, line)) return false;
    std::vector<double> times, submitted;
    for (int i = 0; i < 128; ++i) @autoreleasepool {
        char msg[160];
        snprintf(msg,sizeof msg,"\r\033[2K\033[33mCompiling\033[0m  worker_%03d.mm  %d%%", i, i % 101);
        uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        if (!input(t, msg)) return false;
        id<MTLCommandBuffer> command = [grid render:image drawable:nil completion:nil];
        auto submission = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        [command waitUntilCompleted];
        if (command.status != MTLCommandBufferStatusCompleted) return false;
        if (i >= 8) {
            times.push_back((clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start) / 1e6);
            submitted.push_back((submission - start) / 1e6);
        }
    }
    std::sort(times.begin(), times.end());
    std::sort(submitted.begin(), submitted.end());
    printf("{\"device\":\"%s\",\"width\":%lu,\"height\":%lu,\"frames\":%zu,\"p50_ms\":%.4f,"
           "\"p95_ms\":%.4f,\"p99_ms\":%.4f,\"submit_p50_ms\":%.4f}\n", grid.device.name.UTF8String, (unsigned long)image.width,
           (unsigned long)image.height, times.size(), (times[59]+times[60])/2, times[113], times[118], (submitted[59]+submitted[60])/2);
    return true;
}

int capture(const char *path) {
    uint64_t t = ichor_create(120, 32, 1200);
    if (!t) return 1;
    MetalGrid *grid = [[MetalGrid alloc] initWithTerminal:t scale:2];
    id<MTLTexture> image = texture(grid,120,32);
    bool ok = image != nil;
    if (path) {
        uint8_t data[16384];
        while (ok) {
            size_t n = fread(data, 1, sizeof data, stdin);
            if (!n) break;
            ok = ichor_feed(t, data, n) != 0;
        }
        ok = ok && !ferror(stdin) && ichor_finish(t) && draw(grid, image) && png(image,path);
    } else if (ok) {
        ok = verify(grid,t,image);
    }
    if (!ok) fprintf(stderr,"ICHOR: offscreen render failed\n");
    return ichor_destroy(t) && ok ? 0 : 1;
}
