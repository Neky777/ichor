// Finite mixed-load probe. A 240 Hz stream of ANSI row updates shares a
// visible view with real kernel PTY echo. Keep typing on the first line.
// Count actual drawable presentations, not timer ticks or command buffers.
#import "IchorView.h"
#import <MetalKit/MetalKit.h>
#import <QuartzCore/QuartzCore.h>
#include <algorithm>
#include <cstdio>
#include <util.h>
#include <termios.h>
#include <unistd.h>
#include <vector>

static void check(bool ok, const char *why) {
    if (!ok) {
        fprintf(stderr, "cadence: %s\n", why);
        exit(1);
    }
}

@interface IchorView (Delegate) <MTKViewDelegate>
@end
@interface Cadence : IchorView
- (void)start;
@end

@implementation Cadence {
    NSPanel *_panel;
    dispatch_source_t _timer, _reader;
    int _master, _slave;
    double _start, _end, _key, _last;
    unsigned _serial, _presented, _echo, _sent, _dropped, _idle;
    std::vector<double> _times, _latency;
}

- (void)drawInMTKView:(MTKView *)view {
    const unsigned seq = _serial, echo = _echo;
    __weak Cadence *weakSelf = self;
    self.nextPresentation = ^(NSTimeInterval when) {
      Cadence *v = weakSelf;
      if (!v || !v->_start)
          return;
      if (!when) {
          ++v->_dropped;
          return;
      }
      v->_presented = std::max(v->_presented, seq);
      if (when >= v->_start && when < v->_end)
          v->_times.push_back(when);
      if (when > v->_end + .20)
          ++v->_idle;
      // A dropped drawable does not satisfy the key. A later frame
      // containing the same echo is valid, even after another repaint.
      if (echo && echo == v->_echo && v->_key && v->_echo == v->_sent && when >= v->_key) {
          if (v->_key >= v->_start)
              v->_latency.push_back((when - v->_key) * 1000);
          v->_key = 0;
      }
    };
    [super drawInMTKView:view];
}

- (void)finish {
    check(_times.size() > 10 && _latency.size() >= 10, "no visible timestamps");
    check(_serial == _presented && !_key, "last update or echo missing");
    std::sort(_times.begin(), _times.end());
    std::vector<double> gaps;
    for (size_t i = 1; i < _times.size(); ++i)
        gaps.push_back((_times[i] - _times[i - 1]) * 1000);
    std::sort(gaps.begin(), gaps.end());
    std::sort(_latency.begin(), _latency.end());
    printf("{\"max_hz\":%ld,\"updates\":%u,\"fps\":%.1f,\"p50_gap_ms\":%.2f,\"p95_gap_ms\":%.2f,"
           "\"max_gap_ms\":%.2f,\"keys\":%zu,\"p50_echo_ms\":%.2f,\"p95_echo_ms\":%.2f,"
           "\"dropped\":%u,\"idle_frames\":%u}\n",
           (long)_panel.screen.maximumFramesPerSecond, _serial, _times.size() / (_end - _start),
           gaps[gaps.size() / 2], gaps[gaps.size() * 95 / 100], gaps.back(), _latency.size(),
           _latency[_latency.size() / 2], _latency[_latency.size() * 95 / 100], _dropped, _idle);
    [_panel orderOut:nil];
    dispatch_source_cancel(_reader);
    close(_slave);
    close(_master);
    exit(0);
}

- (void)tick {
    const double now = CACurrentMediaTime();
    if (now >= _end) {
        dispatch_source_cancel(_timer);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                       ^{
                         [self finish];
                       });
        return;
    }
    if (!_key && now - _last > .064 && _end - now > .10) {
        ++_sent;
        _key = _last = now;
        [self insertText:@"x" replacementRange:NSMakeRange(NSNotFound, 0)];
    }
    ++_serial;
    char row[160];
    const int n = snprintf(row, sizeof row,
                           "\0337\033[%u;1H\033[1m%06u\033[0m  "
                           "Building worker  /  snapshot  /  ICHOR  /  %u\033[K\0338",
                           2 + _serial % 20, _serial, _serial);
    check(n > 0 && n < (int)sizeof row && [self feed:[NSData dataWithBytes:row length:n]], "grid");
}

- (void)start {
    check([self prepareDisplay] && openpty(&_master, &_slave, nullptr, nullptr, nullptr) == 0,
          "display/PTY");
    struct termios mode = {};
    check(tcgetattr(_slave, &mode) == 0, "termios");
    mode.c_lflag |= ECHO;
    check(tcsetattr(_slave, TCSANOW, &mode) == 0, "echo");
    const int fd = _master;
    self.sendInput = ^(NSData *bytes) {
      check(bytes.length == 1 && write(fd, bytes.bytes, 1) == 1, "write key");
    };
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_reader, ^{
      char x;
      check(read(fd, &x, 1) == 1 && x == 'x' && self->_key, "read echo");
      ++self->_echo;
      check([self feed:[NSData dataWithBytes:&x length:1]], "echo feed");
    });
    dispatch_resume(_reader);
    _panel = [[NSPanel alloc] initWithContentRect:self.frame
                                        styleMask:NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
    _panel.hidesOnDeactivate = NO;
    _panel.ignoresMouseEvents = YES;
    _panel.level = NSFloatingWindowLevel;
    _panel.contentView = self;
    [_panel center];
    [_panel orderFrontRegardless];
    _start = CACurrentMediaTime() + .6;
    _end = _start + 2.5;
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                              NSEC_PER_SEC / 240, 100000);
    dispatch_source_set_event_handler(_timer, ^{
      [self tick];
    });
    dispatch_resume(_timer);
}
@end

int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        Cadence *v = [[Cadence alloc] initWithColumns:84 rows:21 history:32];
        check(v != nil, "create");
        [v start];
        [NSApp run];
    }
    return 1;
}
