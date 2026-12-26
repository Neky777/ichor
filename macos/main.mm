#import "IchorView.h"
#include "ichor.h"
#include "InputQueue.hpp"
#include <time.h>
#include <algorithm>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <util.h>
#include <unistd.h>

int capture(const char *path);

// Deliberately separate from NEKYIA. Only --shell opens a new local PTY.
// Never attach to existing sessions or relay incoming control strings.
@interface TerminalWindow : IchorView <NSWindowDelegate>
- (instancetype)initWithFD:(int)fd;
- (void)start;
- (void)closePTY;
@end

@implementation TerminalWindow {
    int _fd;
    struct winsize _size;
    dispatch_source_t _reader, _writer;
    ichor::InputQueue _pending;
}

- (instancetype)initWithFD:(int)fd {
    if (!(self = [super initWithColumns:120 rows:32 history:1200])) return nil;
    _fd = fd;
    _size.ws_col = 120;
    _size.ws_row = 32;
    __weak TerminalWindow *weakSelf = self;
    self.sendInput = ^(NSData *bytes) { [weakSelf enqueue:bytes]; };
    self.renderFailed = ^{ [weakSelf.window close]; };
    return self;
}

- (void)layout {
    [super layout];
    if (!_size.ws_col) return;
    struct winsize next = {};
    next.ws_col = std::clamp(int(self.bounds.size.width / 9), 1, 1024);
    next.ws_row = std::clamp(int(self.bounds.size.height / 19), 1, 512);
    if (next.ws_col == _size.ws_col && next.ws_row == _size.ws_row) return;
    if ([self setColumns:next.ws_col rows:next.ws_row]) {
        _size = next;
        if (_fd >= 0) ioctl(_fd, TIOCSWINSZ, &_size);
    }
}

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
    const uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 1000000;
    for (unsigned burst = 0; burst < 8; burst++) {
        ssize_t n = read(_fd, data, sizeof data);
        if (n > 0) {
            NSData *bytes = [NSData dataWithBytesNoCopy:data length:n freeWhenDone:NO];
            if (![self feed:bytes]) { [self.window close]; return; }
            if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline) break;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) break;
        [self.window close];
        return;
    }
    [self setNeedsDisplay:YES];
}

- (void)flushInput {
    if (_fd < 0) return;
    if (!_pending.flush(_fd)) { [self.window close]; return; }
    if (!_pending.pending()) {
        if (_writer) { dispatch_source_cancel(_writer); _writer = nil; }
    } else if (!_writer) {
        __weak TerminalWindow *weakSelf = self;
        _writer = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, _fd, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(_writer, ^{ [weakSelf flushInput]; });
        dispatch_resume(_writer);
    }
}

- (void)enqueue:(NSData *)bytes {
    if (!_pending.append(bytes.bytes, bytes.length)) { NSBeep(); return; }
    if (!_writer) [self flushInput];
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
    TerminalWindow *view = [[TerminalWindow alloc] initWithFD:fd];
    if (!view || ![view prepareDisplay]) { close(fd); return 1; }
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
    window.delegate = nil;
    waitpid(pid, nullptr, WNOHANG);
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "--shell")) return shell();
        if (blood_thread_enter()) return 1;
        int status = 2;
        if (argc == 2 && !strcmp(argv[1], "--check")) status = capture(nullptr);
        else if (argc == 3 && !strcmp(argv[1], "--png")) status = capture(argv[2]);
        else fputs("Usage: ichor-metal --check | --png PATH < replay | --shell\n", stderr);
        blood_thread_leave();
        return status;
    }
}
