#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

// Main-thread only. The embedding application owns input and PTY geometry.
// The host routes encoded keys and terminal protocol replies to the same PTY.
@interface IchorView : NSView <NSTextInputClient>
- (nullable instancetype)initWithColumns:(NSUInteger)columns rows:(NSUInteger)rows
                                history:(NSUInteger)history NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(NSRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
// Opt into drawing. After the initial frame, covered, hidden or detached
// panes release Metal resources after a short grace and resume automatically.
// Feeding bytes, reading history and searching do not require a drawable.
- (BOOL)prepareDisplay;
// Optional host appearance. Transform receives the encoded SGR color, its
// resolved RGB and whether the host may adjust the background.
- (BOOL)configureFont:(NSFont *)font cellSize:(CGSize)size;
@property (nonatomic, copy, nullable) uint32_t (^projectColor)(uint32_t, uint32_t, BOOL);
@property (readonly) BOOL hasScrollback;
@property (nonatomic, copy, nullable) void (^firstFrame)(void);
// Optional one-shot diagnostic. The next submitted drawable reports the
// presentation timestamp in Core Animation host time, or zero if dropped.
@property (nonatomic, copy, nullable) void (^nextPresentation)(NSTimeInterval);
// One shot, in host seconds. The GPU end time can be unavailable (zero).
// Delivered on the main queue for the same drawable as nextPresentation.
@property (nonatomic, copy, nullable) void (^nextFrameTiming)(
    NSTimeInterval draw, NSTimeInterval acquired, NSTimeInterval submitted,
    NSTimeInterval gpuEnd, NSTimeInterval presented);
- (BOOL)feed:(NSData *)data;
- (BOOL)setColumns:(NSUInteger)columns rows:(NSUInteger)rows;
- (void)followOutput;
- (BOOL)handleEditingKey:(NSEvent *)key NS_SWIFT_NAME(handleEditingKey(_:));
// Offer key equivalents from the host's input responder. The query stays
// local to this view and is never written to a shared find pasteboard.
- (BOOL)handleFindKey:(NSEvent *)key russian:(BOOL)russian NS_SWIFT_NAME(handleFindKey(_:russian:));
// Pass an NSTextFinderAction or the matching NSFindPanelAction tag.
- (void)performFindAction:(NSInteger)action russian:(BOOL)russian NS_SWIFT_NAME(performFindAction(_:russian:));
- (void)updateFocus;
- (void)pasteString:(NSString *)text NS_SWIFT_NAME(pasteString(_:));
- (nullable NSString *)explicitLinkAtEvent:(NSEvent *)event NS_SWIFT_NAME(explicitLink(at:));
- (nullable NSString *)linkAtEvent:(NSEvent *)event NS_SWIFT_NAME(link(at:));
@property (readonly) BOOL bracketedPaste;
@property (readonly) BOOL reportsMouse;
@property (readonly) NSArray<NSString *> *liveRows;
@property (readonly) NSArray<NSString *> *footerRows;
@property (readonly) NSData *checkpoint;
@property (nonatomic, copy, nullable) void (^titleChanged)(NSString *);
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
