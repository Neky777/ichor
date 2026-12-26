#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

// Main-thread only. The embedding application owns input and PTY geometry.
// No PTY, command execution, process configuration or terminal replies here.
@interface IchorView : NSView
- (nullable instancetype)initWithColumns:(NSUInteger)columns rows:(NSUInteger)rows
                                history:(NSUInteger)history NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(NSRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
// Hidden readers can consume bytes without allocating a Metal atlas.
- (BOOL)prepareDisplay;
// Optional host appearance. Transform receives the encoded SGR color, its
// resolved RGB and whether the host may adjust the background.
- (BOOL)configureFont:(NSFont *)font cellSize:(CGSize)size;
@property (nonatomic, copy, nullable) uint32_t (^projectColor)(uint32_t, uint32_t, BOOL);
@property (readonly) BOOL hasScrollback;
@property (nonatomic, copy, nullable) void (^firstFrame)(void);
- (BOOL)feed:(NSData *)data;
- (BOOL)setColumns:(NSUInteger)columns rows:(NSUInteger)rows;
- (void)followOutput;
- (void)copy:(nullable id)sender;
- (void)paste:(nullable id)sender;
@property (readonly) BOOL hasSelection;
@property (readonly) NSString *selectedText;
@property (readonly) NSUInteger historyOffset;
@property (nonatomic, weak, nullable) NSView *inputTarget;
@property (nonatomic, copy, nullable) void (^sendInput)(NSData *);
@property (nonatomic, copy, nullable) void (^renderFailed)(void);
@end

NS_ASSUME_NONNULL_END
