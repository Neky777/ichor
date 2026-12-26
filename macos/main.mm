#import "MetalGrid.h"
#import <MetalKit/MetalKit.h>
#import <Carbon/Carbon.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <util.h>
#include <unistd.h>

int capture(const char *path);

// Deliberately separate from NEKYIA. Only --shell opens a new local PTY.
// Never attach to existing sessions or relay incoming control strings.
@interface TerminalWindow : MTKView <MTKViewDelegate, NSWindowDelegate>
- (instancetype)initWithFD:(int)fd handle:(uint64_t)handle;
- (void)start;
- (void)closePTY;
@end

@implementation TerminalWindow {
    uint64_t _terminal;
    int _fd;
    MetalGrid *_grid;
    dispatch_source_t _reader, _writer;
    NSMutableData *_pending;
}

- (instancetype)initWithFD:(int)fd handle:(uint64_t)handle {
    CGFloat scale = NSScreen.mainScreen.backingScaleFactor ?: 1;
    MetalGrid *grid = [[MetalGrid alloc] initWithTerminal:handle scale:scale];
    if (!grid) return nil;
    if (!(self = [super initWithFrame:NSMakeRect(0,0,1080,608) device:grid.device])) return nil;
    _grid = grid;
    _terminal = handle;
    _fd = fd;
    _pending = [NSMutableData data];
    self.paused = YES;
    self.enableSetNeedsDisplay = YES;
    self.delegate = self;
    self.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    return self;
}

- (BOOL)acceptsFirstResponder { return YES; }

- (void)start {
    __weak TerminalWindow *weakSelf = self;
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, _fd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_reader, ^{ [weakSelf drain]; });
    dispatch_resume(_reader);
    [self setNeedsDisplay:YES];
}

- (void)closePTY {
    if (_reader) { dispatch_source_cancel(_reader); _reader = nil; }
    if (_writer) { dispatch_source_cancel(_writer); _writer = nil; }
    if (_fd >= 0) { close(_fd); _fd = -1; }
}

- (void)windowWillClose:(NSNotification *)note {
    [self closePTY];
    [NSApp stop:nil];
    // Wake the run loop even if EOF closed the window inside a dispatch block.
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
        modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
}

- (void)drain {
    if (_fd < 0) return;
    uint8_t data[16384];
    // Yield to AppKit under continuous output. MTKView coalesces invalidations.
    for (unsigned burst = 0; burst < 8; burst++) {
        ssize_t n = read(_fd, data, sizeof data);
        if (n > 0) {
            if (!ichor_feed(_terminal, data, n)) { [self.window close]; return; }
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) break;
        ichor_finish(_terminal);
        [self.window close];
        return;
    }
    [self setNeedsDisplay:YES];
}

- (void)flushInput {
    while (_fd >= 0 && _pending.length) {
        ssize_t sent = write(_fd, _pending.bytes, _pending.length);
        if (sent > 0) {
            [_pending replaceBytesInRange:NSMakeRange(0,sent) withBytes:nullptr length:0];
            continue;
        }
        if (sent < 0 && errno == EINTR) continue;
        if (sent < 0 && errno == EAGAIN) {
            if (_writer) return;
            __weak TerminalWindow *weakSelf = self;
            _writer = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, _fd, 0, dispatch_get_main_queue());
            dispatch_source_set_event_handler(_writer, ^{ [weakSelf flushInput]; });
            dispatch_resume(_writer);
            return;
        }
        [self.window close];
        return;
    }
    if (_writer) { dispatch_source_cancel(_writer); _writer = nil; }
}

- (void)keyDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagCommand) {
        if ([event.charactersIgnoringModifiers.lowercaseString isEqual:@"w"] ||
            [event.charactersIgnoringModifiers.lowercaseString isEqual:@"q"]) [self.window close];
        else [super keyDown:event];
        return;
    }
    NSString *text = event.characters;
    switch (event.keyCode) {
        case kVK_UpArrow: text = @"\033[A"; break;
        case kVK_DownArrow: text = @"\033[B"; break;
        case kVK_RightArrow: text = @"\033[C"; break;
        case kVK_LeftArrow: text = @"\033[D"; break;
        case kVK_Home: text = @"\033[H"; break;
        case kVK_End: text = @"\033[F"; break;
        case kVK_ForwardDelete: text = @"\033[3~"; break;
        default: break;
    }
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!bytes.length) return;
    if (_pending.length + bytes.length > 65536) { NSBeep(); return; }
    [_pending appendData:bytes];
    [self flushInput];
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {
    if (size.width < 1 || size.height < 1 || !_grid) return;
    CGFloat scale = self.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor;
    if (![_grid resizeWidth:size.width height:size.height scale:scale ?: 1]) return;
    struct winsize ws = {};
    ws.ws_row = _grid.rows;
    ws.ws_col = _grid.columns;
    if (_fd >= 0) ioctl(_fd, TIOCSWINSZ, &ws);
    [self setNeedsDisplay:YES];
}

- (void)drawInMTKView:(MTKView *)view {
    if (!_grid.rows) [self mtkView:view drawableSizeWillChange:view.drawableSize];
    id<CAMetalDrawable> drawable = view.currentDrawable;
    if (drawable) [_grid render:drawable.texture drawable:drawable];
}
@end

static int shell(void) {
    const char *program = getenv("SHELL");
    if (!program || *program != '/') program = "/bin/sh";
    struct winsize size = {};
    size.ws_row = 32; size.ws_col = 120;
    int fd;
    setenv("TERM", "xterm-256color", 1);
    setenv("COLORTERM", "truecolor", 1);
    pid_t pid = forkpty(&fd, nullptr, nullptr, &size);
    if (pid < 0) { perror("forkpty"); return 1; }
    if (!pid) { execl(program, program, "-i", (char *)nullptr); _exit(127); }
    if (fcntl(fd, F_SETFL, O_NONBLOCK) == -1) { close(fd); return 1; }
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    uint64_t handle = ichor_create(120,32,1200);
    TerminalWindow *view = handle ? [[TerminalWindow alloc] initWithFD:fd handle:handle] : nil;
    if (!view) { close(fd); if (handle) ichor_destroy(handle); return 1; }
    NSWindow *window = [[NSWindow alloc] initWithContentRect:view.frame
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskResizable|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    window.title = @"ICHOR";
    window.backgroundColor = NSColor.blackColor;
    window.contentMinSize = NSMakeSize(216,114);
    window.contentResizeIncrements = NSMakeSize(9,19);
    window.contentView = view;
    window.delegate = view;
    [window center];
    [window makeFirstResponder:view];
    [window makeKeyAndOrderFront:nil];
    [view start];
    [NSApp activate];
    [NSApp run];
    [view closePTY];
    view.delegate = nil;
    window.delegate = nil;
    waitpid(pid, nullptr, WNOHANG);
    return ichor_destroy(handle) ? 0 : 1;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (blood_thread_enter()) return 1;
        int status = 2;
        if (argc == 2 && !strcmp(argv[1], "--check")) status = capture(nullptr);
        else if (argc == 3 && !strcmp(argv[1], "--png")) status = capture(argv[2]);
        else if (argc == 2 && !strcmp(argv[1], "--shell")) status = shell();
        else fputs("Usage: ichor-metal --check | --png PATH < replay | --shell\n", stderr);
        blood_thread_leave();
        return status;
    }
}
