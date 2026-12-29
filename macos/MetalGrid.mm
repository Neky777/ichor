#import "MetalGrid.h"
#import <CoreText/CoreText.h>
#include "Viewport.hpp"
#include <algorithm>
#include <unordered_map>
#include <vector>

// The GPU composites a background, a glyph, decorations and the cursor
// in one instanced pass. Coordinates are integral backing pixels.
static NSString *const shader = @R"metal(
#include <metal_stdlib>
using namespace metal;
struct Tile { uint pos, fg, bg; ushort slot, flags; };
struct Varying {
    float4 pos [[position]];
    float2 px;
    uint2 uv [[flat]];
    uint fg [[flat]];
    uint bg [[flat]];
    uint flags [[flat]];
};
vertex Varying grid_quad(uint v [[vertex_id]], uint i [[instance_id]],
                    constant uint4 &size [[buffer(0)]], device const Tile *tiles [[buffer(1)]]) {
    Tile t = tiles[i];
    float2 corner = float2(v & 1, v >> 1);
    float2 local = corner * float2(size.x * (1u + (t.slot >> 13)), size.y);
    float2 origin = float2(t.pos & 65535, t.pos >> 16) * float2(size.xy);
    float2 p = (origin + local) / float2(size.zw);
    Varying o;
    o.pos = float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1);
    o.px = local;
    uint slot = t.slot & 4095u;
    o.uv = uint2((slot % 64) * 2 * size.x, (slot / 64) * size.y);
    o.fg = t.fg; o.bg = t.bg; o.flags = t.flags | (t.slot & 4096u);
    return o;
}
float3 rgb(uint c) {
    return float3(c >> 16, (c >> 8) & 255, c & 255) / 255.0;
}
fragment float4 ink(Varying in [[stage_in]], texture2d<float, access::read> atlas [[texture(0)]],
                    constant uint4 &size [[buffer(0)]]) {
    uint2 pixel = uint2(in.px);
    uint f = in.flags;
    float3 fg = rgb(in.fg), bg = rgb(in.bg);
    if (f & 2) fg = mix(bg, fg, 0.56);
    if (f & 32) { float3 tmp = fg; fg = bg; bg = tmp; }
    uint thickness = max(1u, size.y / 18u);
    if (f & 512) { fg = float3(1.0); bg = float3(0.27); }
    if ((f & 1024) && (pixel.x < thickness || pixel.y < thickness ||
                        pixel.x + thickness >= size.x || pixel.y + thickness >= size.y))
        return float4(0.60,0.60,0.60,1.0);
    if (f & 256) { fg = float3(0.0); bg = float3(0.94); }
    if ((f & 64) || in.fg == in.bg) return float4(bg, 1);
    if (((f & 8) && pixel.y >= size.y - thickness * 2 && pixel.y < size.y - thickness) ||
        ((f & 128) && pixel.y >= size.y / 2 && pixel.y < size.y / 2 + thickness))
        return float4(fg, 1);
    if (f & 4096u) {
        // Four adjacent R8 texels hold one premultiplied RGBA pixel.
        uint2 p = in.uv + uint2(4 * pixel.x, pixel.y);
        float3 src = float3(atlas.read(p).r, atlas.read(p + uint2(1,0)).r, atlas.read(p + uint2(2,0)).r);
        float alpha = atlas.read(p + uint2(3,0)).r;
        return float4(bg + (src - bg * alpha) * ((f & 2) ? 0.56 : 1.0), 1);
    }
    float a = in.uv.x || in.uv.y ? atlas.read(in.uv + pixel).r : 0.0;
    return float4(mix(bg, fg, a), 1);
}
)metal";

// Bits 0..11 address the glyph, bit 12 selects RGBA, bit 13 spans two cells.
struct Tile { uint32_t pos, fg, bg; uint16_t slot, flags; };
static_assert(sizeof(Tile) == 16);
static constexpr uint32_t maxSlots = 4096;
static constexpr uint32_t atlasFull = UINT32_MAX;

// Check the actual fallback fonts after Core Text shapes the whole cluster.
static bool hasColorRun(CTLineRef line) {
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    for (CFIndex i = 0; i < CFArrayGetCount(runs); ++i) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, i);
        CTFontRef font = (CTFontRef)CFDictionaryGetValue(CTRunGetAttributes(run), kCTFontAttributeName);
        if (font && (CTFontGetSymbolicTraits(font) & kCTFontTraitColorGlyphs)) return true;
    }
    return false;
}

static uint32_t color(uint32_t c, uint32_t fallback) {
    static const uint32_t ansi[] = {
        0x101012,0xec6973,0x8fd5ab,0xecc587,0x78aff9,0xcc9ae6,0x83d3df,0xdedee1,
        0x737379,0xff8690,0xa9e6bf,0xf9d694,0x9cc6ff,0xd4b1f4,0xa9eded,0xffffff
    };
    if (!c) return fallback;
    if (c >> 24 == 2) return c & 0xffffff;
    int n = c & 255;
    if (n < 16) return ansi[n];
    if (n >= 232) return (8 + 10 * (n - 232)) * 0x010101;
    n -= 16;
    auto ramp = [](int v) { return v ? 55 + 40 * v : 0; };
    return (ramp(n / 36) << 16) | (ramp(n / 6 % 6) << 8) | ramp(n % 6);
}

// These instances belong to a single glyph atlas. Keep just occupied
// cells. The GPU buffers rotate independently while frames are in flight.
struct TileRow {
    std::vector<Tile> tiles;
    uint64_t epoch = 0;
    uint32_t y = 0;
    int cursor = -1;
};

@implementation MetalGrid {
    uint64_t _handle, _epoch;
    ichor_IchorViewport _viewport;
    std::vector<TileRow> _cache;
    CGFloat _scale;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipeline;
    id<MTLTexture> _atlas;
    NSFont *_fonts[4], *_baseFont;
    CGSize _cellSize;
    std::unordered_map<uint64_t, uint32_t> _slots;
    std::unordered_map<std::u32string, uint32_t> _clusters;
    struct { uint32_t key, slot; } _recent[256];
    uint32_t _nextMask, _nextGroup, _capacity;
    std::vector<uint8_t> _bitmap, _dirty;
    std::vector<ichor_IchorCell> _cells, _probe;
    ichor_IchorView _view;
    id<MTLBuffer> _buffers[3];
    dispatch_semaphore_t _free;
    unsigned _next;
}

- (instancetype)initWithTerminal:(uint64_t)handle scale:(CGFloat)scale {
    if (!(self = [super init])) return nil;
    _handle = handle;
    _device = MTLCreateSystemDefaultDevice();
    _queue = [_device newCommandQueue];
    if (!_queue) { NSLog(@"Metal device unavailable"); return nil; }
    NSError *error = nil;
    id<MTLLibrary> library = [_device newLibraryWithSource:shader options:nil error:&error];
    if (!library) { NSLog(@"%@", error); return nil; }
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = [library newFunctionWithName:@"grid_quad"];
    descriptor.fragmentFunction = [library newFunctionWithName:@"ink"];
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    _pipeline = [_device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    if (!_pipeline) { NSLog(@"%@", error); return nil; }
    _free = dispatch_semaphore_create(3);
    [self setBackingScale:scale];
    return self;
}

@synthesize projectColor = _projectColor;
- (void)setProjectColor:(uint32_t (^)(uint32_t, uint32_t, BOOL))project {
    _projectColor = [project copy];
    ++_epoch;
}

- (void)resetAtlas {
    ++_epoch;
    _atlas = nil;
    _capacity = 0;
    _nextMask = 1; // Slot zero is the empty mask.
    _nextGroup = 4;
    memset(_recent, 0, sizeof _recent);
    _slots.clear();
    _clusters.clear();
}

// Start with four rows. Growth preserves every UV, including those already
// in the current instance buffer. The GPU only reads these shared textures.
- (BOOL)allocateAtlas:(uint32_t)slots {
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
              width:_tileWidth * 128 height:_tileHeight * (slots / 64) mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [_device newTextureWithDescriptor:desc];
    if (!texture) return NO;
    if (_atlas) {
        const NSUInteger pitch = _atlas.width;
        std::vector<uint8_t> pixels(pitch * _tileHeight);
        const NSUInteger height = _atlas.height;
        for (NSUInteger y = 0; y < height; y += _tileHeight) {
            const auto row = MTLRegionMake2D(0, y, pitch, _tileHeight);
            [_atlas getBytes:pixels.data() bytesPerRow:pitch fromRegion:row mipmapLevel:0];
            [texture replaceRegion:row mipmapLevel:0 withBytes:pixels.data() bytesPerRow:pitch];
        }
    }
    _atlas = texture;
    _capacity = slots;
    return YES;
}

- (void)configureFont:(NSFont *)font cellSize:(CGSize)size {
    if ([_baseFont isEqual:font] && CGSizeEqualToSize(_cellSize, size)) return;
    _baseFont = font;
    _cellSize = size;
    [self setBackingScale:_scale];
}

- (void)setBackingScale:(CGFloat)scale {
    _scale = scale;
    _tileWidth = MAX(1L, lround((_cellSize.width ?: 9) * scale));
    _tileHeight = MAX(1L, lround((_cellSize.height ?: 19) * scale));
    for (unsigned i = 0; i < 4; ++i) {
        NSFont *font = [NSFont monospacedSystemFontOfSize:14 * scale weight:(i & 1) ? NSFontWeightBold : NSFontWeightRegular];
        if (_baseFont) {
            NSFontManager *manager = NSFontManager.sharedFontManager;
            font = [manager convertFont:_baseFont toSize:_baseFont.pointSize * scale];
            if (i & 1) font = [manager convertFont:font toHaveTrait:NSBoldFontMask];
        }
        _fonts[i] = (i & 2) ? [[NSFontManager sharedFontManager] convertFont:font toHaveTrait:NSItalicFontMask] : font;
    }
    [self resetAtlas];
}

- (BOOL)resizeWidth:(NSUInteger)width height:(NSUInteger)height scale:(CGFloat)scale {
    if (_scale != scale) [self setBackingScale:scale];
    NSUInteger cols = MIN(1024, MAX(1, width / _tileWidth));
    NSUInteger rows = MIN(512, MAX(1, height / _tileHeight));
    if (_columns == cols && _rows == rows) return YES;
    if (!ichor_resize(_handle, (uint32_t)cols, (uint32_t)rows)) return NO;
    _columns = cols; _rows = rows;
    _cells.resize(cols * rows);
    _dirty.resize(rows);
    _cache.resize(rows);
    ++_epoch;
    _viewport = {};
    return YES;
}

// Rasterize only on cache misses. Bit 12 tags color in the cached slot.
- (uint32_t)glyph:(ichor_IchorCell)c width:(uint32_t)width row:(uint32_t)row x:(uint32_t)x {
    if ((c.scalar == 32 && !c.mark) || !c.scalar) return 0;
    unsigned face = (c.flags & 1) | ((c.flags & 4) >> 1);
    uint64_t key = c.scalar | (uint64_t(face) << 42) | (uint64_t(width) << 44);
    std::u32string composed;
    uint32_t scalars[16];
    unsigned n = ichor::cluster(_handle, row, x, c, scalars);
    if (n > 1) {
        for (unsigned j = 0; j < n; ++j) composed.push_back(scalars[j]);
        composed.push_back(face | (width << 2));
        auto existing = _clusters.find(composed);
        if (existing != _clusters.end()) return existing->second;
    } else {
        auto found = _slots.find(key);
        if (found != _slots.end()) return found->second;
    }
    if (_nextGroup == _capacity) return atlasFull;
    uint32_t slot;
    @autoreleasepool {
        NSString *text = [[NSString alloc] initWithBytes:scalars length:n * sizeof(uint32_t) encoding:NSUTF32LittleEndianStringEncoding];
        if (!text) return 0;
        NSFont *font = _fonts[face];
        NSAttributedString *attr = [[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName:font, NSForegroundColorAttributeName:NSColor.whiteColor
        }];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)attr);
        const bool rgba = (n > 1 || c.scalar >= 128) && hasColorRun(line)
                       && std::find(scalars, scalars + n, 0xfe0eu) == scalars + n;
        const NSUInteger pitch = 2 * _tileWidth;
        const NSUInteger stride = pitch * (rgba ? 4 : 1);
        _bitmap.assign(stride * _tileHeight, 0);
        CGColorSpaceRef space = rgba ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(_bitmap.data(), pitch, _tileHeight, 8, stride, space,
                                                  rgba ? kCGImageAlphaPremultipliedLast : kCGImageAlphaNone);
        CGColorSpaceRelease(space);
        if (!ctx) { CFRelease(line); return 0; }
        CGContextSetShouldAntialias(ctx, true);
        CGContextSetAllowsFontSmoothing(ctx, true);
        CGContextSetShouldSmoothFonts(ctx, true);
        CGContextSetShouldSubpixelPositionFonts(ctx, true);
        CGContextSetShouldSubpixelQuantizeFonts(ctx, false);
        CGRect bounds = rgba ? CTLineGetImageBounds(line, ctx) : CGRectZero;
        if (!CGRectIsEmpty(bounds)) {
            CGFloat fit = std::min({1.0, _tileWidth * width / bounds.size.width, _tileHeight / bounds.size.height});
            CGContextTranslateCTM(ctx, _tileWidth * width * 0.5, _tileHeight * 0.5);
            CGContextScaleCTM(ctx, fit, fit);
            CGContextSetTextPosition(ctx, -CGRectGetMidX(bounds), -CGRectGetMidY(bounds));
        } else {
            CGFloat baseline = round((_tileHeight - font.ascender - font.descender) / 2);
            CGFloat advance = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
            CGFloat left = round((_tileWidth * width - advance) / 2);
            CGContextSetTextPosition(ctx, left, baseline);
        }
        CTLineDraw(line, ctx);
        CFRelease(line);
        CGContextRelease(ctx);
        // A group holds four masks or one RGBA glyph. Keep the partial
        // mask group across color inserts. No glyph crosses a texture row.
        if (rgba) {
            slot = _nextGroup;
            _nextGroup += 4;
        } else {
            if (!(_nextMask % 4)) {
                _nextMask = _nextGroup;
                _nextGroup += 4;
            }
            slot = _nextMask++;
        }
        [_atlas replaceRegion:MTLRegionMake2D(slot % 64 * pitch, slot / 64 * _tileHeight, stride, _tileHeight)
                  mipmapLevel:0 withBytes:_bitmap.data() bytesPerRow:stride];
        if (rgba) slot |= 4096u;
    }
    if (n > 1) _clusters.emplace(std::move(composed), slot);
    else _slots.emplace(key, slot);
    return slot;
}

- (NSPoint)cursor { return NSMakePoint(_view.cursor_x, _view.cursor_y); }

- (BOOL)hasLiveChanges {
    if (!_viewport.revision || _viewport.offset || _historyOffset) return YES;
    ichor_IchorView live;
    const auto revision = ichor_changes(_handle, _viewport.revision, &live, _dirty.data(), _dirty.size());
    if (!revision || live.rows != _rows || live.cols != _columns || live.alternate != _view.alternate ||
        live.history_rows != _view.history_rows || live.cursor_visible != _view.cursor_visible ||
        (live.cursor_visible && (live.cursor_x != _view.cursor_x || live.cursor_y != _view.cursor_y))) return YES;

    // Reject larger repaints before reading any rows. A full mask can also
    // mean a scroll or buffer switch, even on a one- or two-row grid.
    constexpr unsigned maxProbeRows = 2;
    uint32_t rows[maxProbeRows];
    unsigned count = 0;
    for (uint32_t y = 0; y < _rows; ++y) {
        if (!_dirty[y]) continue;
        if (count == maxProbeRows) return YES;
        rows[count++] = y;
    }
    if (count == _rows) return YES;
    if (count) _probe.resize(_columns);
    // Start at the last status line, where the changing counter usually is.
    while (count) {
        const auto y = rows[--count];
        const auto slot = (_viewport.top + y) % _rows;
        if (ichor_read_row(_handle, live.history_rows + y, _probe.data(), _columns) != revision ||
            memcmp(_probe.data(), _cells.data() + slot * _columns, _columns * sizeof(ichor_IchorCell))) return YES;
        // The native cell exposes only the first mark of a cluster.
        if (std::any_of(_probe.begin(), _probe.end(), [](const auto &c) { return c.mark != 0; })) return YES;
    }
    // Only this reader advances. Its snapshot is still exact at this revision.
    _view = live; // IME placement still follows a hidden cursor.
    _viewport.revision = revision;
    return NO;
}

- (id<MTLCommandBuffer>)render:(id<MTLTexture>)target drawable:(id<CAMetalDrawable>)drawable
                        completion:(void (^)(BOOL ok))completion {
    if (!target || !_columns || (!_atlas && ![self allocateAtlas:256])) return nil;
    if (_historyOffset > UINT32_MAX) return nil;
    auto next = _viewport;
    if (!ichor_viewport_snapshot(_handle, uint32_t(_historyOffset), &next, &_view, _cells.data(),
                                 _cells.size(), _dirty.data(), _dirty.size())) return nil;
    // A failed submission must never leave new cells paired with old tiles.
    _viewport = {};
    if (_view.cols != _columns || _view.rows != _rows) return nil;
    id<MTLCommandBuffer> cb = [_queue commandBuffer];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    // Blank cells skip tile emission. Clear them with the same default background
    // as glyph cells, including the uncovered margin at the edge of the drawable.
    auto project = _projectColor;
    const uint32_t paper = project ? project(0, 0, YES) : 0;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(
        ((paper >> 16) & 255) / 255.0, ((paper >> 8) & 255) / 255.0, (paper & 255) / 255.0, 1);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [cb renderCommandEncoderWithDescriptor:pass];
    if (!encoder) return nil;
    dispatch_semaphore_wait(_free, DISPATCH_TIME_FOREVER);
    // Only a committed frame owns a slot. A failed attempt must retry the
    // same slot while the other two may still be in flight.
    const unsigned n = _next;
    auto abortFrame = [&]() -> id<MTLCommandBuffer> {
        [encoder endEncoding];
        dispatch_semaphore_signal(_free);
        return nil;
    };
    NSUInteger length = _cells.size() * sizeof(Tile);
    if (_buffers[n].length < length) _buffers[n] = [_device newBufferWithLength:length options:MTLResourceStorageModeShared];
    id<MTLBuffer> buffer = _buffers[n];
    if (!buffer) return abortFrame();
    Tile *tiles = static_cast<Tile *>(buffer.contents);
    uint32_t sizes[] = {(uint32_t)_tileWidth,(uint32_t)_tileHeight,(uint32_t)target.width,(uint32_t)target.height};
    [encoder setRenderPipelineState:_pipeline];
    [encoder setVertexBytes:sizes length:sizeof sizes atIndex:0];
    [encoder setFragmentBytes:sizes length:sizeof sizes atIndex:0];
    NSUInteger first = 0, count = 0;
    auto flush = [&]() {
        if (count == first) return;
        [encoder setVertexBuffer:buffer offset:first * sizeof(Tile) atIndex:1];
        [encoder setFragmentTexture:_atlas atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:count - first];
        first = count;
    };
    // Resolve each run once. Keep host callbacks out of the per-glyph path.
    uint32_t lastFG = UINT32_MAX, lastBG = UINT32_MAX, fg = 0, bg = 0;
    bool allowBackground = false;
    for (uint32_t y = 0; y < _rows; ++y) {
        const auto slot = (next.top + y) % _rows;
        auto &row = _cache[slot];
        const NSUInteger start = y * _columns;
        const bool selectedRow = _selection.length && start < NSMaxRange(_selection)
                              && start + _columns > _selection.location;
        // The cursor has independent damage, even on a clean row.
        const int cursorKey = _view.cursor_visible && y == _view.cursor_y
            ? int(2 * _view.cursor_x + _inactiveCursor) : -1;
        const bool cacheable = !selectedRow;
        if (cacheable && !_dirty[y] && row.epoch == _epoch && row.cursor == cursorKey) {
            if (row.y == y) {
                std::copy(row.tiles.begin(), row.tiles.end(), tiles + count);
            } else {
                // A retained row moved on screen. Rebase just its packed Y,
                // leaving glyphs, colors and in-flight GPU buffers alone.
                std::transform(row.tiles.begin(), row.tiles.end(), tiles + count, [y](Tile t) {
                    t.pos = (t.pos & 0xffffu) | (y << 16);
                    return t;
                });
            }
            count += row.tiles.size();
            continue;
        }
        const NSUInteger base = count;
        const auto epoch = _epoch;
        const auto *cells = _cells.data() + slot * _columns;
        for (uint32_t x = 0; x < _columns; ++x) {
            size_t index = start + x;
            const auto &c = cells[x];
            if (!c.scalar) continue;
            uint32_t width = x+1 < _columns && !cells[x + 1].scalar ? 2 : 1;
            bool cursor = _view.cursor_visible && y == _view.cursor_y && x <= _view.cursor_x && _view.cursor_x < x + width;
            bool selected = _selection.length && index < NSMaxRange(_selection) && index + width > _selection.location;
            if (!selected && c.scalar == 32 && !c.mark && !c.bg && !(c.flags & 0xac) && !cursor) continue;
            // One direct lookup for common scalars. Marked cells require the
            // entire cluster, even when their first two scalars agree.
            auto &recent = _recent[c.scalar & 255];
            const uint32_t key = c.scalar | ((c.flags & 5) << 21) | (width << 24);
            uint32_t glyph = 0;
            if (!c.mark && recent.key == key) glyph = recent.slot;
            else if (c.scalar != 32 || c.mark) {
                const uint32_t ordinal = _view.history_rows - (uint32_t)_historyOffset + y;
                glyph = [self glyph:c width:width row:ordinal x:x];
                if (glyph == atlasFull) {
                    const auto capacity = std::min(maxSlots, _capacity * 2);
                    if (_capacity == maxSlots) { flush(); [self resetAtlas]; }
                    if (![self allocateAtlas:capacity]) return abortFrame();
                    glyph = [self glyph:c width:width row:ordinal x:x];
                }
                if (!glyph || glyph == atlasFull) return abortFrame();
                if (!c.mark) recent = {key, glyph};
            }
            if (lastFG != c.fg) {
                lastFG = c.fg;
                fg = color(c.fg, 0xededee);
                if (project) fg = project(c.fg, fg, NO);
            }
            // Never reveal text hidden by equal foreground and background.
            const bool adjust = !(c.flags & 32) && c.fg != c.bg;
            if (lastBG != c.bg || allowBackground != adjust) {
                lastBG = c.bg;
                allowBackground = adjust;
                bg = color(c.bg, paper);
                if (project && c.bg) bg = project(c.bg, bg, adjust);
            }
            const auto flags = c.flags | (selected ? 512u : cursor ? (_inactiveCursor ? 1024u : 256u) : 0u);
            tiles[count++] = Tile{x | (y << 16), fg, bg, uint16_t(glyph | ((width - 1) << 13)), uint16_t(flags)};
        }
        // A row that straddles atlas pages must be rebuilt next frame.
        row.epoch = cacheable && epoch == _epoch ? epoch : 0;
        if (row.epoch) {
            row.y = y;
            row.cursor = cursorKey;
            row.tiles.assign(tiles + base, tiles + count);
        }
    }
    flush();
    [encoder endEncoding];
    if (drawable) [cb presentDrawable:drawable];
    dispatch_semaphore_t available = _free;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        if (completed.error) NSLog(@"Metal: %@", completed.error);
        dispatch_semaphore_signal(available);
        if (completion) completion(completed.status == MTLCommandBufferStatusCompleted);
    }];
    _viewport = next;
    _next = (n + 1) % 3;
    [cb commit];
    return cb;
}
@end
