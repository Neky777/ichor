#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include "ichor.h"

// Owns the display cache for one caller-owned ICHOR handle. All calls
// except command completion happen on the handle's creating thread.
@interface MetalGrid : NSObject
@property(readonly) id<MTLDevice> device;
@property NSUInteger historyOffset;
@property NSRange selection;
@property BOOL inactiveCursor;
@property (nonatomic, copy) uint32_t (^projectColor)(uint32_t, uint32_t, BOOL);
- (void)configureFont:(NSFont *)font cellSize:(CGSize)size;
@property(readonly) NSPoint cursor;
@property(readonly) NSUInteger columns;
@property(readonly) NSUInteger rows;
@property(readonly) NSUInteger tileWidth;
@property(readonly) NSUInteger tileHeight;
- (instancetype)initWithTerminal:(uint64_t)handle scale:(CGFloat)scale;
- (BOOL)resizeWidth:(NSUInteger)width height:(NSUInteger)height scale:(CGFloat)scale;
// Feed-only check. Advances this reader only if the live cells are unchanged.
- (BOOL)hasLiveChanges;
- (id<MTLCommandBuffer>)render:(id<MTLTexture>)target drawable:(id<CAMetalDrawable>)drawable
                        completion:(void (^)(BOOL ok))completion;
@end
