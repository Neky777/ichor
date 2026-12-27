// Link like tests/input.mm. No PTY or ordered window. Only the visibility
// signal is simulated; draws and completions use the real Metal device.
#import "IchorView.h"
#import <Carbon/Carbon.h>
#import <MetalKit/MetalKit.h>
#import <QuartzCore/QuartzCore.h>
#include <cassert>
#include <cfloat>
#include <mach/mach.h>

@interface OffscreenWindow : NSWindow
@property(nonatomic) BOOL exposed;
@end
@implementation OffscreenWindow
- (NSWindowOcclusionState)occlusionState {
    return _exposed ? NSWindowOcclusionStateVisible : (NSWindowOcclusionState)0;
}
- (void)setExposed:(BOOL)value {
    _exposed = value;
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidChangeOcclusionStateNotification object:self];
}
@end

// Exercise the same search without ordering the floating find panel.
@interface IchorView (Probe)
- (void)searchFor:(NSString *)query exact:(BOOL)exact;
- (void)stepFind:(int)delta;
- (void)tick:(CADisplayLink *)clock;
- (NSRect)cursorRect;
@end

static void drain(double seconds) {
    @autoreleasepool {
        [CATransaction flush];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
    }
}

static double footprint() {
    task_vm_info_data_t info = {};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    assert(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS);
    return info.phys_footprint / 1048576.;
}

int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        OffscreenWindow *window = [[OffscreenWindow alloc] initWithContentRect:NSMakeRect(0,0,1080,684)
            styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        NSView *host = [[NSView alloc] initWithFrame:window.contentView.bounds];
        [window.contentView addSubview:host];
        IchorView *view = [[IchorView alloc] initWithColumns:120 rows:36 history:200];
        [host addSubview:view];
        __block int ready = 0, colors = 0;
        view.firstFrame = ^{ ++ready; };
        view.renderFailed = ^{ assert(false && "Metal failed"); };
        view.projectColor = ^uint32_t(uint32_t, uint32_t rgb, BOOL) { ++colors; return rgb; };
        auto feed = ^(NSString *s) { assert([view feed:[s dataUsingEncoding:NSUTF8StringEncoding]]); };
        __weak MTKView *canvas;
        __weak id grid;
        id<MTLDevice> device;
        @autoreleasepool {
            view.hidden = YES;
            assert([view prepareDisplay]);
            view.hidden = NO;
            feed(@"needle\r\n");
            for (int i = 0; i < 60; ++i) feed(@"row\r\n");
            feed(@"draft");
            drain(0.5);
            assert(ready == 1 && colors && view.hasScrollback);
            canvas = [view valueForKey:@"canvas"];
            grid = [view valueForKey:@"grid"];
            device = canvas.device;
            assert(grid && device && !window.visible);
        }
        const int before = colors;
        feed(@"\033[?20");
        const auto hot = device.currentAllocatedSize;
        const double ram = footprint();
        drain(2.1);
        drain(0.1);
        const auto cold = device.currentAllocatedSize;
        fprintf(stderr, "Covered pane: Metal %.2f -> %.2f MiB, process footprint %.2f -> %.2f MiB\n",
               hot / 1048576., cold / 1048576., ram, footprint());
        assert(!canvas && !grid && cold < hot);
        feed(@"04h-restored");
        assert(view.bracketedPaste && [view.liveRows.lastObject hasPrefix:@"draft-restored"]);
        [view selectAll:nil];
        NSString *selection = view.selectedText;
        assert([selection hasPrefix:@"needle"]);
        [view searchFor:@"needle" exact:YES];
        drain(0.15);
        const auto offset = view.historyOffset;
        assert(offset && colors == before && ![view valueForKey:@"canvas"]);
        assert([view prepareDisplay] && ![view valueForKey:@"grid"]);
        window.exposed = YES;
        drain(0.4);
        assert(ready == 1 && colors > before && view.historyOffset == offset);
        assert([view.selectedText isEqual:selection]);
        [view followOutput];
        [view stepFind:1];
        assert(view.historyOffset == offset);

        // Fire the one-shot deadline synchronously to retire a submitted
        // frame before its completion can reach the main queue.
        @autoreleasepool {
            MTKView *active = [view valueForKey:@"canvas"];
            host.hidden = YES;
            NSTimer *deadline = [view valueForKey:@"retireTimer"];
            assert(deadline.valid);
            host.hidden = NO;
            assert(!deadline.valid && active == [view valueForKey:@"canvas"]);
            [active draw];
            assert([[view valueForKey:@"inFlight"] unsignedIntValue] > 0);
            [view removeFromSuperview];
            [[view valueForKey:@"retireTimer"] fire];
            assert(![view valueForKey:@"canvas"] && ![view valueForKey:@"grid"]);
            feed(@"-detached");
            window.exposed = NO;
            [host addSubview:view];
            drain(0.1);
            assert(![view valueForKey:@"canvas"] && ![[view valueForKey:@"inFlight"] unsignedIntValue]);
        }
        const int detached = colors;
        window.exposed = YES;
        drain(0.4);
        assert(colors > detached && ready == 1 && !window.visible);
        assert([view.liveRows.lastObject hasPrefix:@"draft-restored-detached"]);
        assert(![[view valueForKey:@"inFlight"] unsignedIntValue]);

        // While the link is active, a repaint elsewhere can arrive before
        // the PTY echo. Check submissions synchronously, without a tick.
        [view followOutput];
        feed(@"\0337\033[1;1Hstream\0338");
        __block NSUInteger keys = 0;
        view.sendInput = ^(NSData *bytes) {
            assert([bytes isEqual:[@"x" dataUsingEncoding:NSUTF8StringEncoding]]);
            ++keys;
        };
        [view insertText:@"x" replacementRange:NSMakeRange(NSNotFound, 0)];
        // Keep the test independent of wall time if the process is suspended.
        [view setValue:@(DBL_MAX) forKey:@"echoUntil"];
        feed(@"\0337\033[2;1Hmore\0338");
        assert(keys == 1 && [view.liveRows.lastObject isEqual:@"draft-restored-detached"]);
        assert([[view valueForKey:@"dirty"] boolValue] && ![[view valueForKey:@"inFlight"] unsignedIntValue]);
        feed(@"x");
        assert([view.liveRows.lastObject isEqual:@"draft-restored-detachedx"]);
        assert(![[view valueForKey:@"dirty"] boolValue] && [[view valueForKey:@"inFlight"] unsignedIntValue] == 1);
        CAMetalLayer *layer = (CAMetalLayer *)[[view valueForKey:@"canvas"] layer];
        assert(!layer.displaySyncEnabled);
        [view setValue:@(CACurrentMediaTime() - 1) forKey:@"lastImmediate"];
        feed(@"y");
        assert([[view valueForKey:@"dirty"] boolValue] && [[view valueForKey:@"inFlight"] unsignedIntValue] == 1);

        // An unordered window may receive no display ticks. Drive them
        // explicitly, with the real link and Metal completion path.
        auto dirty = [&] { return [[view valueForKey:@"dirty"] boolValue]; };
        auto paint = [&] {
            CADisplayLink *clock = [view valueForKey:@"clock"];
            assert(dirty() && clock && !clock.paused);
            [view tick:clock];
            assert(!dirty() && [[view valueForKey:@"inFlight"] unsignedIntValue]);
            [view tick:clock];
            assert(clock.paused);
            drain(0.04);
        };
        paint();
        assert(layer.displaySyncEnabled);
        CADisplayLink *clock = [view valueForKey:@"clock"];
        __block NSString *title;
        __block NSData *reply;
        view.titleChanged = ^(NSString *text) { title = text; };
        view.sendInput = ^(NSData *bytes) { reply = bytes; };
        feed(@"\033]2;quiet\007\033[5n\033[?2004l\033[31m");
        assert([title isEqual:@"quiet"] && !view.bracketedPaste);
        assert([reply isEqual:[@"\033[0n" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert(!dirty() && clock.paused);
        feed(@"\033[1;1H"); // Visible cursor motion alone wakes.
        paint();
        feed(@"\033[?25l");
        paint();
        feed(@"\033[2;3H");
        assert(!dirty() && clock.paused && NSEqualPoints(view.cursorRect.origin, NSMakePoint(18,19)));
        feed(@"\033[3;1Hstatus");
        paint();
        for (int i = 0; i < 100; ++i) feed(@"\033[3;1Hstatus");
        assert(!dirty() && clock.paused);

        // Identical two-row updates stay idle. A separate footer must not
        // accumulate with already verified rows in the next change mask.
        NSString *status = @"\033[31m\033[3;1H\033[2Kstatus\033[5;1H\033[2Kworker";
        NSString *footer = @"\033[6;1H\033[2Kready";
        NSString *all = [status stringByAppendingString:footer];
        feed(all);
        paint();
        for (int i = 0; i < 100; ++i) {
            feed(status);
            feed(footer);
        }
        assert(!dirty() && clock.paused);
        feed(all); // Three rows in one feed exceed the comparison budget.
        paint();
        feed(@"\033[3;1Hstatus\033[5;1H\033[32mworker"); // Only the second row's color changes.
        paint();
        feed(@"\033[4;1H👩🏽‍💻");
        paint();
        feed(@"\033[31m\033[3;1Hstatus\033[32m\033[4;1H👩🏽‍🚀"); // Same base and first mark.
        paint();
        feed(@"\033[?25h");
        paint();
        [view selectAll:nil];
        paint();
        [view followOutput];
        paint();

        // A pinned historical page stays still until the ring evicts it.
        feed(@"\033[36;1H");
        for (int i = 0; i < 20; ++i) feed(@"row\r\n");
        paint();
        [view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:0 context:nil
            characters:@"\uf700" charactersIgnoringModifiers:@"\uf700" isARepeat:NO keyCode:kVK_UpArrow]];
        paint();
        const auto pinned = view.historyOffset;
        assert(pinned >= 36);
        feed(@"\033[36;1Hnext\r\n");
        assert(view.historyOffset == pinned + 1 && !dirty() && clock.paused);
        while (view.historyOffset < 200) {
            const auto previous = view.historyOffset;
            feed(@"next\r\n");
            assert(view.historyOffset == previous + 1 && !dirty());
        }
        feed(@"evict\r\n");
        paint();
        [view followOutput];
        paint();
        assert(view.historyOffset == 0 && !window.visible);

        // A scroll over a blank alternate screen changes neither the cells
        // nor the history length. Its full mask still forces a new snapshot.
        assert([view setColumns:120 rows:2]);
        [view layoutSubtreeIfNeeded];
        paint();
        feed(@"\033[?1049h\033[?25l\033[2;1H");
        paint();
        feed(@"\n");
        paint();
        feed(@"\033[?1049l");
        paint();
        puts("PASS: control traffic, two-row status, cursor, style, cluster, selection, resize and scroll wakeups");
        [view removeFromSuperview];
        puts("PASS: covered handoff, release, parser, history, find, grace, late completion, wake and echo priority");
    }
}
