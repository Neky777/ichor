#import "IchorView.h"
#include <cassert>

// Model a host that forwards input to its display. Stop after one round
// trip so the original bug fails the test without overflowing the stack.
@interface ForwardingHost : NSView
@property (weak) IchorView *display;
@property (nonatomic) int wheelCalls;
@property (nonatomic) int keyCalls;
@end
@implementation ForwardingHost
- (void)scrollWheel:(NSEvent *)event {
    if (++_wheelCalls == 1) [self.display scrollWheel:event];
}
- (void)keyDown:(NSEvent *)event {
    if (++_keyCalls == 1) [self.display keyDown:event];
}
@end

static bool routesOnce() {
    ForwardingHost *host = [ForwardingHost new];
    IchorView *view = [[IchorView alloc] initWithColumns:24 rows:4 history:10];
    assert(view && [view feed:[@"1\r\n2\r\n3\r\n4\r\n5\r\n6" dataUsingEncoding:NSUTF8StringEncoding]]);
    [host addSubview:view];
    host.display = view;
    view.inputTarget = host;
    auto wheel = ^(int dx, int dy) {
        CGEventRef raw = CGEventCreateScrollWheelEvent(nullptr, kCGScrollEventUnitPixel, 2, dy, dx);
        NSEvent *event = [NSEvent eventWithCGEvent:raw];
        CFRelease(raw);
        assert(event && event.scrollingDeltaX == dx && event.scrollingDeltaY == dy);
        host.wheelCalls = 0;
        [host scrollWheel:event];
        return host.wheelCalls;
    };
    int horizontal = wheel(60, 0);
    int diagonal = wheel(-40, 4);
    assert(view.historyOffset == 0);
    view.frame = NSMakeRect(0, 0, 240, 90);
    // Four 19 pt rows plus 14 pt of margin. A small reversal must keep
    // the signed remainder (17 - 2 + 4 is one row).
    assert([view configureFont:[NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular]
                      cellSize:CGSizeMake(9, 19)]);
    wheel(0, 17);
    wheel(0, -2);
    assert(view.historyOffset == 0);
    wheel(0, 4);
    assert(view.historyOffset == 1);
    [view followOutput];
    wheel(0, 18);
    assert([view feed:[@"\033[?1000h" dataUsingEncoding:NSUTF8StringEncoding]]);
    wheel(0, 10);
    assert([view feed:[@"\033[?1000l" dataUsingEncoding:NSUTF8StringEncoding]]);
    wheel(0, 12);
    assert(view.historyOffset == 0);
    int vertical = wheel(2, 80);
    assert(view.historyOffset == 2);
    [view followOutput];
    NSEvent *key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:0 context:nil
        characters:@"k" charactersIgnoringModifiers:@"k" isARepeat:NO keyCode:40];
    [host keyDown:key];
    printf("Embedded host calls: horizontal %d, diagonal %d, vertical %d, unclaimed Command %d\n",
           horizontal, diagonal, vertical, host.keyCalls);
    return horizontal == 1 && diagonal == 1 && vertical == 1 && host.keyCalls == 1;
}

// A background launch can be covered for the entire renderer handoff.
// Never order this window on screen, so the display link cannot drive it.
static bool startsCovered() {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,400,128)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    IchorView *view = [[IchorView alloc] initWithColumns:32 rows:4 history:10];
    window.contentView = view;
    __block bool ready = false;
    view.firstFrame = ^{ ready = true; };
    assert(!(window.occlusionState & NSWindowOcclusionStateVisible));
    if (![view prepareDisplay] || ![view feed:[@"draft" dataUsingEncoding:NSUTF8StringEncoding]]) return false;
    [window.contentView layoutSubtreeIfNeeded];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:1];
    while (!ready && until.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    [view selectAll:nil];
    bool ok = ready && [view.selectedText hasPrefix:@"draft"];
    window.contentView = nil;
    return ok;
}

int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        if (!routesOnce()) return 2;
        if (!startsCovered()) { fputs("Missing initial frame or draft while covered\n", stderr); return 3; }
        puts("PASS: initial frame and draft while the host window is covered");
        IchorView *v = [[IchorView alloc] initWithColumns:24 rows:4 history:6];
        assert(v && [v prepareDisplay] && !v.hasSelection);
        assert([v feed:[@"é 京都 👩🏽‍💻" dataUsingEncoding:NSUTF8StringEncoding]]);
        [v selectAll:nil];
        assert(v.hasSelection && [v.selectedText hasPrefix:@"é 京都 👩🏽‍💻"]);
        NSFont *font = [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular];
        assert([v configureFont:font cellSize:CGSizeMake(8, 16)]);
        assert(![v configureFont:font cellSize:CGSizeZero]);
        assert([v.selectedText hasPrefix:@"é 京都 👩🏽‍💻"]);
        NSView *target = [NSView new];
        v.inputTarget = target;
        assert(![v hitTest:NSMakePoint(4, 4)]);
        v.inputTarget = nil;
        assert([v hitTest:NSMakePoint(4, 4)] == v);
        [v followOutput];
        assert(!v.hasSelection);
        NSMutableData *input=[NSMutableData data];
        v.sendInput = ^(NSData *bytes) { [input appendData:bytes]; };
        assert([v feed:[@"\033[?2004h\033[?1h" dataUsingEncoding:NSUTF8StringEncoding]]);
        [v selectAll:nil];
        [v pasteString:@"\033\u009B\177"];
        assert(v.hasSelection && !input.length);
        [v pasteString:@"Привет\r\n👩🏽‍💻\rмир\u009B201~"];
        assert(!v.hasSelection && [input isEqual:[@"\033[200~Привет\n👩🏽‍💻\nмир201~\033[201~" dataUsingEncoding:NSUTF8StringEncoding]]);
        [input setLength:0];
        [v pasteString:@"x\033[201~\r\n✓"];
        NSEvent *up = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"↑" charactersIgnoringModifiers:@"↑" isARepeat:NO keyCode:126];
        [v keyDown:up];
        assert([input isEqual:[@"\033[200~x[201~\n✓\033[201~\033OA" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert([v feed:[@"\033[?2004l\033[?1l" dataUsingEncoding:NSUTF8StringEncoding]]);
        [input setLength:0];
        [v keyDown:up];
        [v pasteString:@"京"];
        [(id<NSTextInputClient>)v setMarkedText:@"zhong" selectedRange:NSMakeRange(5,0) replacementRange:NSMakeRange(NSNotFound,0)];
        [(id<NSTextInputClient>)v insertText:@"中" replacementRange:NSMakeRange(NSNotFound,0)];
        assert([input isEqual:[@"\033[A京中" dataUsingEncoding:NSUTF8StringEncoding]]);
        [input setLength:0];
        __block NSString *title;
        v.titleChanged = ^(NSString *s) { title = s; };
        assert([v feed:[@"\033cparent\033]2;ICHOR\007\033[5n\033[?1049h\033[?1000;1006;2004h\033[32mα京都" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert([title isEqual:@"ICHOR"] && [input isEqual:[@"\033[0n" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert(v.reportsMouse && v.bracketedPaste && [v.footerRows.firstObject hasPrefix:@"α京都"]);
        NSData *frozen = v.checkpoint;
        [input setLength:0];
        title = nil;
        assert([v feed:frozen]);
        assert(!input.length && !title && v.reportsMouse && v.bracketedPaste);
        assert([v.liveRows.firstObject hasPrefix:@"α京都"]);
        assert([v feed:[@"\033[?1049l" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert([v.liveRows.firstObject hasPrefix:@"parent"]);
        IchorView *wrapped = [[IchorView alloc] initWithColumns:8 rows:5 history:8];
        assert([wrapped feed:[@"src/worker/item\r\nabc1234中\r\n" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert([wrapped feed:wrapped.checkpoint]);
        [wrapped selectAll:nil];
        assert([wrapped.selectedText hasPrefix:@"src/worker/item\nabc1234中\n"]);
        puts("PASS: screen handoff, primary and alternate rows, one reply and one title");
        puts("PASS: cursor mode, paste framing, embedded ESC, newline normalization and IME commit");
    }
}
