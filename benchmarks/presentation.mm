// Local, disposable latency probe: committed text -> PTY line discipline
// echo -> IchorView -> Metal drawable presentation. No global input hooks.
#import "IchorView.h"
#import <QuartzCore/QuartzCore.h>
#include <algorithm>
#include <cstdio>
#include <termios.h>
#include <unistd.h>
#include <util.h>
#include <vector>

static void require(bool ok, const char *reason) {
    if (!ok) { fprintf(stderr, "presentation: %s\n", reason); exit(1); }
}

@interface LatencyProbe : NSObject
- (void)start;
@end

@implementation LatencyProbe {
    NSPanel *_panel;
    IchorView *_view;
    dispatch_source_t _reader;
    int _master, _slave;
    bool _waiting;
    unsigned _warm, _idleFrames, _dropped;
    CFTimeInterval _sent;
    std::vector<double> _ms;
}

- (void)send {
    _waiting = true;
    _sent = CACurrentMediaTime();
    [_view insertText:@"x" replacementRange:NSMakeRange(NSNotFound,0)];
}

- (void)idle {
    __weak LatencyProbe *weakSelf = self;
    _view.nextPresentation = ^(NSTimeInterval) {
        LatencyProbe *probe = weakSelf;
        if (probe) { ++probe->_idleFrames; [probe idle]; }
    };
}

- (void)echo {
    char byte = 0;
    require(_waiting && read(_master, &byte, 1) == 1 && byte == 'x', "unexpected echo");
    _waiting = false;
    __weak LatencyProbe *weakSelf = self;
    _view.nextPresentation = ^(NSTimeInterval time) { [weakSelf presented:time]; };
    require([_view feed:[NSData dataWithBytes:&byte length:1]], "grid");
}

- (void)presented:(NSTimeInterval)time {
    if (time <= _sent) { require(++_dropped < 12, "no presentation timestamps"); }
    else if (_warm++ >= 6) _ms.push_back((time - _sent) * 1000.);
    if (_ms.size() < 60) {
        // Desynchronize submissions from the display refresh cycle.
        auto delay = (1 + (_warm * 7) % 17) * NSEC_PER_MSEC;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay), dispatch_get_main_queue(), ^{ [self send]; });
        return;
    }
    std::sort(_ms.begin(), _ms.end());
    printf("{\"path\":\"insertText-pty-echo-presented\",\"max_hz\":%ld,\"samples\":%zu,"
           "\"p50_ms\":%.3f,\"p95_ms\":%.3f,\"dropped\":%u,\"idle_frames_1s\":%u}\n",
           (long)_panel.screen.maximumFramesPerSecond, _ms.size(), (_ms[29]+_ms[30])/2, _ms[56], _dropped, _idleFrames);
    [_panel orderOut:nil];
    dispatch_source_cancel(_reader);
    close(_slave);
    close(_master);
    exit(0);
}

- (void)start {
    require(openpty(&_master, &_slave, nullptr, nullptr, nullptr) == 0, "PTY unavailable");
    struct termios mode = {};
    require(tcgetattr(_slave, &mode) == 0, "termios");
    mode.c_lflag |= ECHO;
    require(tcsetattr(_slave,TCSANOW,&mode) == 0, "echo");
    _view = [[IchorView alloc] initWithColumns:80 rows:8 history:32];
    require(_view && [_view prepareDisplay], "Metal unavailable");
    int fd = _master;
    _view.sendInput = ^(NSData *bytes) {
        require(bytes.length == 1 && write(fd, bytes.bytes, 1) == 1, "PTY write");
    };
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_reader, ^{ [self echo]; });
    dispatch_resume(_reader);
    _panel = [[NSPanel alloc] initWithContentRect:_view.frame styleMask:NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered defer:NO];
    _panel.hidesOnDeactivate = NO;
    _panel.level = NSFloatingWindowLevel;
    _panel.contentView = _view;
    _panel.ignoresMouseEvents = YES;
    [_panel center];
    [_panel orderFrontRegardless];
    [_view feed:[@"ICHOR   /   PTY echo to Metal presentation\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        [self idle];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            self->_view.nextPresentation = nil;
            [self send];
        });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        require(false, "timeout (requires a visible Mac desktop)");
    });
}
@end

int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        LatencyProbe *probe = [LatencyProbe new];
        [probe start];
        [NSApp run];
    }
    return 1;
}
