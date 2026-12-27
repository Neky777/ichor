#import <QuartzCore/QuartzCore.h>
#import "IchorView.h"
#import "MetalGrid.h"
#import <MetalKit/MetalKit.h>
#import <Carbon/Carbon.h>
#include <memory>
#include "Find.hpp"
#import "FindPanel.h"
#include "Handoff.hpp"
#include "KeyEncoding.hpp"

// Blood handles and AppKit surfaces have the same main-thread lifetime.
static NSUInteger users;
static constexpr NSUInteger maxRows = 512;
@interface IchorView () <MTKViewDelegate>
@end

@interface IchorFrameClock : NSObject
@property(nonatomic,weak) IchorView *owner;
@end
@interface IchorView (Frames)
- (void)tick:(CADisplayLink *)clock;
@end
@implementation IchorFrameClock
- (void)tick:(CADisplayLink *)clock { [self.owner tick:clock]; }
@end

// Allocated only for an explicit one-shot timing probe.
struct IchorFrameProbe {
    CFTimeInterval submitted = 0;
    id<MTLCommandBuffer> buffer = nil;
};

@implementation IchorView {
    CADisplayLink *_clock;
    BOOL _dirty, _primed, _primeQueued, _displayRequested, _hasFrame;
    NSTimer *_retireTimer;
    uint64_t _displayGeneration;
    MTKView *_canvas;
    MetalGrid *_grid;
    NSFont *_baseFont;
    CGSize _cellSize;
    ichor::Viewport _port;
    BOOL _registered, _drawPending;
    unsigned _inFlight, _retries;
    CFTimeInterval _echoUntil, _lastImmediate;
    uint64_t _echoRevision;
    ichor_IchorView _inputView;
    CGFloat _remainder;
    BOOL _wheelPrecise, _wheelReports;
    uint32_t _modes;
    BOOL _focused;
    unsigned _pressed;
    CALayer *_rail;
    NSTextField *_composition;
    NSRange _markedSelection;
    IchorFindPanel *_findPanel;
    CAShapeLayer *_findCurrent, *_findOthers;
    std::unique_ptr<ichor::Find> _find;
    std::optional<int64_t> _lastMatch;
    uint64_t _lastGeneration;
    uint32_t _lastColumns, _lastRows;
    NSString *_findQuery;
    int64_t _findTop;
    int _findSteps;
    BOOL _findExact, _findScheduled, _findDirty, _findBusy, _findReveal, _findBelow;
}

- (instancetype)initWithColumns:(NSUInteger)cols rows:(NSUInteger)rows history:(NSUInteger)history {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 9 * cols, 19 * rows)])) return nil;
    if (!NSThread.isMainThread || !cols || !rows || cols > 1024 || rows > maxRows || history > 100000) return nil;
    if (!users && blood_thread_enter() != 0) return nil;
    ++users;
    _registered = YES;
    _port.handle = ichor_create((uint32_t)cols, (uint32_t)rows, (uint32_t)history);
    if (!_port.handle) return nil;
    self.wantsLayer = YES;
    self.layer.backgroundColor = NSColor.blackColor.CGColor;
    _rail = [CALayer layer];
    _rail.cornerRadius = 1.5;
    _rail.backgroundColor = [NSColor colorWithWhite:0.82 alpha:0.7].CGColor;
    _rail.hidden = YES;
    [self.layer addSublayer:_rail];
    if (![self setColumns:cols rows:rows]) return nil;
    return self;
}

@synthesize projectColor = _projectColor;
- (void)setProjectColor:(uint32_t (^)(uint32_t, uint32_t, BOOL))project {
    _projectColor = [project copy];
    _grid.projectColor = _projectColor;
    [self invalidateFrame];
}
- (BOOL)configureFont:(NSFont *)font cellSize:(CGSize)size {
    if (!font || !(size.width >= 1 && size.width <= 32 && size.height >= 1 && size.height <= 64)) return NO;
    if ([_baseFont isEqual:font] && CGSizeEqualToSize(_cellSize, size)) return YES;
    _remainder = 0;
    _baseFont = font;
    _cellSize = size;
    [_grid configureFont:font cellSize:size];
    return [self setColumns:_port.cols rows:_port.rows];
}

- (BOOL)displayVisible {
    return self.window && !self.isHiddenOrHasHiddenAncestor &&
           (self.window.occlusionState & NSWindowOcclusionStateVisible);
}

- (BOOL)maySubmitFrame {
    // Only the initial handoff may submit into a covered window.
    return self.window && !self.isHiddenOrHasHiddenAncestor &&
           ((!_hasFrame && !_primed) || (self.window.occlusionState & NSWindowOcclusionStateVisible));
}

- (void)retireDisplay {
    ++_displayGeneration;
    [self resetFrameClock];
    _primeQueued = _primed = _drawPending = NO;
    _inFlight = 0;
    // Committed command buffers retain their resources until completion.
    // Never wait on the GPU or let old callbacks touch a replacement grid.
    _canvas.delegate = nil;
    [_canvas releaseDrawables];
    [_canvas removeFromSuperview];
    _canvas = nil;
    _grid = nil;
}

- (void)updateDisplayVisibility {
    if (!_displayRequested) return;
    if ([self displayVisible]) {
        [_retireTimer invalidate];
        _retireTimer = nil;
    } else {
        [self resetFrameClock];
        _drawPending = NO;
        if (_canvas && !_retireTimer) {
            __weak IchorView *weakSelf = self;
            _retireTimer = [NSTimer timerWithTimeInterval:2 repeats:NO block:^(NSTimer *timer) {
                IchorView *view = weakSelf;
                if (!view || timer != view->_retireTimer) return;
                view->_retireTimer = nil;
                if ([view displayVisible]) return;
                // A slow first handoff must still notify the host. Its
                // completion restarts the grace without polling the GPU.
                if (!view->_hasFrame && (view->_inFlight ||
                    (view->_primeQueued && [view maySubmitFrame]))) return;
                [view retireDisplay];
            }];
            [NSRunLoop.mainRunLoop addTimer:_retireTimer forMode:NSRunLoopCommonModes];
        }
    }
    if (![self maySubmitFrame]) return;
    if (_findPanel) self.needsLayout = YES;
    if (_canvas) [self invalidateFrame];
    else [self scheduleFrame];
}

- (BOOL)prepareDisplay {
    if (_canvas || (_displayRequested && ![self maySubmitFrame])) return YES;
    CGFloat scale = self.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    _grid = [[MetalGrid alloc] initWithTerminal:_port.handle scale:scale];
    if (!_grid) return NO;
    if (_baseFont) [_grid configureFont:_baseFont cellSize:_cellSize];
    _grid.projectColor = _projectColor;
    _canvas = [[MTKView alloc] initWithFrame:self.bounds device:_grid.device];
    if (!_canvas) { _grid = nil; return NO; }
    _canvas.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    _canvas.autoResizeDrawable = NO;
    _canvas.paused = YES;
    // Keep the newest grid in memory, not in an extra queued drawable.
    ((CAMetalLayer *)_canvas.layer).maximumDrawableCount = 2;
    _canvas.preferredFramesPerSecond = self.window.screen.maximumFramesPerSecond ?: NSScreen.mainScreen.maximumFramesPerSecond ?: 60;
    _canvas.enableSetNeedsDisplay = NO;
    _canvas.delegate = self;
    [self addSubview:_canvas positioned:NSWindowBelow relativeTo:nil];
    [_rail removeFromSuperlayer];
    [self.layer addSublayer:_rail];
    if (![self setColumns:_port.cols rows:_port.rows]) {
        [self retireDisplay];
        return NO;
    }
    _displayRequested = YES;
    self.needsLayout = YES;
    [self updateDisplayVisibility];
    return YES;
}

- (void)dealloc {
    [_retireTimer invalidate];
    [_clock invalidate];
    _canvas.delegate = nil;
    if (_port.handle) ichor_destroy(_port.handle);
    if (_registered && --users == 0) blood_thread_leave();
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return !self.inputTarget; }
// The embedding control routes clicks, links, wheel events and drops.
- (NSView *)hitTest:(NSPoint)point { return !self.inputTarget && [super hitTest:point] ? self : nil; }
- (BOOL)hasScrollback { return !_port.state.alternate && _port.state.history_rows != 0; }
- (void)viewDidHide { [self dismissFind:NO]; [super viewDidHide]; [self updateDisplayVisibility]; }
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (window != self.window) [self dismissFind:NO];
    [super viewWillMoveToWindow:window];
}
- (void)viewDidUnhide { [super viewDidUnhide]; [self updateDisplayVisibility]; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.IBeamCursor]; }
- (NSUInteger)historyOffset { return _port.offset; }
- (void)layout {
    [super layout];
    if (!_canvas) return;
    // Keep partial cells in the host margin instead of stretching every
    // glyph to fill it. Hit testing uses the very same viewport.
    NSRect frame = self.bounds;
    if (_baseFont && self.window) {
        CGFloat scale = self.window.backingScaleFactor;
        frame.size.width = MIN(frame.size.width, _canvas.drawableSize.width / scale);
        frame.size.height = MIN(frame.size.height, _canvas.drawableSize.height / scale);
    }
    _canvas.frame = frame;
    if (_findPanel) [self drawFind];
    [self invalidateFrame];
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (_grid && _port.cols && ![self setColumns:_port.cols rows:_port.rows]) [self failed];
}
- (void)failed { if (self.renderFailed) self.renderFailed(); }
// The link follows the pane across screens. One empty tick puts it to
// sleep. The weak proxy lets an idle pane and its Metal resources go away.
- (void)scheduleFrame {
    // A background launch may never receive a display tick. Submit the
    // initial grid once after layout so the host can finish its handoff.
    if (!_primed) {
        if (_primeQueued) return;
        _primeQueued = YES;
        const auto generation = _displayGeneration;
        __weak IchorView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            IchorView *view = weakSelf;
            if (!view || generation != view->_displayGeneration) return;
            // AppKit can still be walking the view tree during unhide.
            if (!view->_canvas && [view maySubmitFrame] && ![view prepareDisplay]) {
                view->_primeQueued = NO;
                [view failed];
                return;
            }
            if (!view->_primed && [view maySubmitFrame]) [view layoutSubtreeIfNeeded];
            view->_primeQueued = NO;
            if (!view->_primed && [view maySubmitFrame]) [view->_canvas draw];
        });
        return;
    }
    if (!_clock) {
        IchorFrameClock *target = [IchorFrameClock new];
        target.owner = self;
        _clock = [self displayLinkWithTarget:target selector:@selector(tick:)];
        const float hz = self.window.screen.maximumFramesPerSecond ?: 60;
        _canvas.preferredFramesPerSecond = (NSInteger)hz;
        _clock.preferredFrameRateRange = CAFrameRateRangeMake(hz,hz,hz);
        [_clock addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
    if (_dirty) return;
    _dirty = YES;
    if (_clock.paused) _clock.paused = NO;
}
- (void)tick:(CADisplayLink *)clock {
    if (clock != _clock) return;
    if (!_dirty || ![self displayVisible]) {
        clock.paused = YES;
        _dirty = NO;
        return;
    }
    _dirty = NO;
    [_canvas draw];
}
- (void)updateRail {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rail.hidden = !_port.offset;
    if (_port.offset) {
        CGFloat h = self.bounds.size.height;
        CGFloat len = MIN(h, MAX(16, h * _port.rows / (_port.state.history_rows + _port.rows)));
        CGFloat pos = (h - len) * (1.0 - (double)_port.offset / _port.state.history_rows);
        _rail.frame = CGRectMake(self.bounds.size.width - 4, pos, 3, len);
    }
    [CATransaction commit];
}
- (void)invalidateFrame {
    if (!_canvas || !_port.rows || ![self maySubmitFrame]) return;
    if (_port.offset || !_rail.hidden) [self updateRail];
    [self scheduleFrame];
}
- (BOOL)setColumns:(NSUInteger)cols rows:(NSUInteger)rows {
    if (!cols || !rows || cols > 1024 || rows > maxRows) return NO;
    CGFloat scale = self.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    CGSize size = CGSizeMake(cols * lround((_cellSize.width ?: 9) * scale),
                             rows * lround((_cellSize.height ?: 19) * scale));
    if (size.width > 16384 || size.height > 16384) return NO;
    if (_grid) {
        if (![_grid resizeWidth:size.width height:size.height scale:scale]) return NO;
    } else if (!ichor_resize(_port.handle, (uint32_t)cols, (uint32_t)rows)) { return NO; }
    if (cols != _port.cols || rows != _port.rows) _remainder = 0;
    if (!_port.sync((uint32_t)cols, (uint32_t)rows)) return NO;
    if (_find && !_find->compatible(_port)) [self refreshFind];
    if (_canvas && !CGSizeEqualToSize(_canvas.drawableSize, size)) {
        _canvas.drawableSize = size;
        self.needsLayout = YES;
    }
    [self invalidateFrame];
    return YES;
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}
- (void)drawInMTKView:(MTKView *)view {
    if (view != _canvas || !_port.rows || NSIsEmptyRect(view.bounds) || ![self maySubmitFrame]) return;
    // Keep AppKit responsive even when the GPU falls behind. The next
    // completion schedules one redraw of the newest grid, with no lost bytes.
    if (_inFlight >= 2) { _drawPending = YES; return; }
    // A confirmed echo may bypass the compositor queue for a short typing
    // burst. Restore sync on the next ordinary draw, with no idle timer.
    // Output still uses the display link. Wheel gestures end the burst.
    CAMetalLayer *layer = (CAMetalLayer *)view.layer;
    if (_lastImmediate && (CACurrentMediaTime() - _lastImmediate >= 0.120 || _port.offset))
        _lastImmediate = 0;
    BOOL synchronized = !_lastImmediate;
    if (layer.displaySyncEnabled != synchronized) layer.displaySyncEnabled = synchronized;

    auto timing = self.nextFrameTiming;
    const auto draw = timing ? CACurrentMediaTime() : 0;
    id<CAMetalDrawable> drawable = view.currentDrawable;
    if (!drawable) {
        // A drawable can be temporarily unavailable during a resize.
        // Retry the final update even when the PTY has gone quiet.
        if (++_retries <= 3) [self scheduleFrame];
        else { _retries = 0; [self failed]; }
        return;
    }
    std::shared_ptr<IchorFrameProbe> probe;
    if (timing) {
        const auto acquired = CACurrentMediaTime();
        self.nextFrameTiming = nil;
        probe = std::make_shared<IchorFrameProbe>();
        [drawable addPresentedHandler:^(id<MTLDrawable> frame) {
            const auto time = frame.presentedTime;
            dispatch_async(dispatch_get_main_queue(), ^{
                timing(draw, acquired, probe->submitted, probe->buffer.GPUEndTime, time);
                probe->buffer = nil;
            });
        }];
    }
    if (_findPanel && _findTop != _port.top()) [self drawFind];
    _primed = YES;
    _dirty = NO;
    _retries = 0;
    _drawPending = NO;
    if (self.nextPresentation) {
        void (^presented)(NSTimeInterval) = self.nextPresentation;
        self.nextPresentation = nil;
        [drawable addPresentedHandler:^(id<MTLDrawable> frame) {
            NSTimeInterval time = frame.presentedTime;
            dispatch_async(dispatch_get_main_queue(), ^{ presented(time); });
        }];
    }
    _grid.inactiveCursor = !self.window.isKeyWindow || self.window.firstResponder != (self.inputTarget ?: self);
    _grid.historyOffset = _port.offset;
    auto span = _port.visible();
    _grid.selection = NSMakeRange(span.first, span.second - span.first);
    __weak IchorView *weakSelf = self;
    const auto generation = _displayGeneration;
    ++_inFlight;
    id<MTLCommandBuffer> submitted = [_grid render:drawable.texture drawable:drawable completion:^(BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            IchorView *view = weakSelf;
            if (!view || generation != view->_displayGeneration) return;
            --view->_inFlight;
            if (!ok) { [view failed]; return; }
            if (!view->_hasFrame) {
                view->_hasFrame = YES;
                if (!view->_retireTimer && ![view displayVisible]) [view updateDisplayVisibility];
            }
            if (view.firstFrame) {
                void (^ready)(void) = view.firstFrame;
                view.firstFrame = nil;
                ready();
            }
            if (generation == view->_displayGeneration && view->_drawPending && [view maySubmitFrame]) {
                view->_drawPending = NO;
                [view->_canvas draw];
            }
        });
    }];
    if (probe) {
        probe->submitted = CACurrentMediaTime();
        probe->buffer = submitted;
    }
    if (!submitted) { --_inFlight; [self failed]; }
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self resetFrameClock];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center removeObserver:self name:NSWindowDidBecomeKeyNotification object:nil];
    [center removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
    [center removeObserver:self name:NSWindowDidChangeOcclusionStateNotification object:nil];
    [center removeObserver:self name:NSWindowDidChangeScreenNotification object:nil];
    if (self.window) {
        for (NSNotificationName name in @[NSWindowDidChangeOcclusionStateNotification, NSWindowDidChangeScreenNotification])
            [center addObserver:self selector:@selector(windowChanged:) name:name object:self.window];
        for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [center addObserver:self selector:@selector(focusChanged:) name:name object:self.window];
    }
    [self updateFocus];
    [self updateDisplayVisibility];
}
- (void)resetFrameClock {
    [_clock invalidate];
    _clock = nil;
    _dirty = NO;
    _retries = 0;
    _echoRevision = 0;
    _lastImmediate = 0;
}
- (void)windowChanged:(NSNotification *)note {
    if ([note.name isEqual:NSWindowDidChangeScreenNotification]) [self resetFrameClock];
    [self updateDisplayVisibility];
}
- (void)focusChanged:(NSNotification *)note { [self updateFocus]; }
- (void)updateFocus {
    BOOL focused = self.window.isKeyWindow && self.window.firstResponder == (self.inputTarget ?: self);
    if (_focused == focused) return;
    _focused = focused;
    if (!focused) {
        _echoRevision = 0;
        _lastImmediate = 0;
    }
    if ((_modes & 16) && self.sendInput) self.sendInput([NSData dataWithBytes:focused ? "\033[I" : "\033[O" length:3]);
    [self invalidateFrame];
}
- (BOOL)becomeFirstResponder {
    if (![super becomeFirstResponder]) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{ [self updateFocus]; });
    return YES;
}
- (BOOL)resignFirstResponder {
    if (![super resignFirstResponder]) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{ [self updateFocus]; });
    return YES;
}

// A stream can repaint other rows before the PTY responds. Remember the
// pre-input cursor and revision without retaining any keystrokes.
- (void)sendKeyboardInput:(NSData *)bytes {
    if (!bytes.length || !self.sendInput) return;
    _echoRevision = 0;
    if (_primed && _hasFrame && [self displayVisible]) {
        _echoRevision = ichor_active_view(_port.handle, &_inputView);
        _echoUntil = CACurrentMediaTime() + 0.050;
    }
    self.sendInput(bytes);
}

- (BOOL)consumeEchoPriority {
    const auto now = CACurrentMediaTime();
    if (now >= _echoUntil || _port.offset || _retries || ![self displayVisible]) {
        _echoRevision = 0;
        return NO;
    }
    // This independent change mask never advances the Metal snapshot.
    // Include edits at a stationary cursor (e.g. the right margin).
    ichor_IchorView live;
    uint8_t dirty[maxRows];
    if (!ichor_changes(_port.handle, _echoRevision, &live, dirty, sizeof dirty) ||
        live.cursor_y >= live.rows || live.rows != _inputView.rows || live.cols != _inputView.cols ||
        live.alternate != _inputView.alternate) {
        _echoRevision = 0;
        return NO;
    }
    if (live.cursor_x == _inputView.cursor_x && live.cursor_y == _inputView.cursor_y &&
        !dirty[live.cursor_y]) return NO;
    _echoRevision = 0;
    if (now - _lastImmediate < 1. / MAX(1, _canvas.preferredFramesPerSecond)) return NO;
    _lastImmediate = now;
    return YES;
}

- (BOOL)feed:(NSData *)data {
    if (!data.length) return YES;
    const auto oldOffset = _port.offset;
    const auto oldTop = _port.top();
    const auto selecting = _port.selecting;
    if (!ichor_feed(_port.handle, (const uint8_t *)data.bytes, data.length) || !_port.sync(_port.cols, _port.rows)) return NO;
    if (_findPanel) [self refreshFind];
    _modes = ichor_input_modes(_port.handle);
    uint8_t buf[4096];
    auto count = ichor_drain_replies(_port.handle, buf, sizeof buf);
    if (count && self.sendInput) self.sendInput([NSData dataWithBytes:buf length:count]);
    count = ichor_drain_title(_port.handle, buf, sizeof buf);
    if (count && self.titleChanged) {
        NSString *value = [[NSString alloc] initWithBytes:buf length:count encoding:NSUTF8StringEncoding];
        if (value) self.titleChanged(value);
    }
    // Pull one draw forward even when the display link is active. The
    // delegate clears coalesced damage or defers to an in-flight completion.
    if (_echoRevision && [self consumeEchoPriority]) {
        [_canvas draw];
        return YES;
    }
    if (!_canvas || (_primed && _retireTimer)) return YES;
    if (_primed && !_retries && _port.selecting == selecting && !self.nextPresentation && !self.nextFrameTiming) {
        if (!oldOffset && !_port.offset) {
            // A pending tick takes the latest snapshot. Leave layout,
            // focus, palette and visibility invalidations unconditional.
            if (_dirty || ![_grid hasLiveChanges]) return YES;
        } else if (oldOffset >= _port.rows && _port.top() == oldTop && _port.offset >= _port.rows) {
            // The entire viewport is still in retained history. Live
            // output can move the scrollbar without changing a pixel of text.
            if (oldOffset != _port.offset && [self maySubmitFrame]) [self updateRail];
            return YES;
        }
    }
    [self invalidateFrame];
    return YES;
}

// Find never borrows the selection or moves the terminal cursor. Only the
// reader offset changes, and Escape returns to the pre-search reading point.
- (void)positionFind {
    if (!_findPanel || !self.window) return;
    NSRect area = [self.window convertRectToScreen:[self convertRect:self.visibleRect toView:nil]];
    CGFloat width = std::clamp(area.size.width - 16, 204., 316.);
    NSRect frame = NSMakeRect(NSMaxX(area) - width - 8, NSMaxY(area) - 42, width, 34);
    if (_findCurrent.path && area.size.height > 90) {
        NSRect hit = [self.window convertRectToScreen:[self convertRect:CGPathGetBoundingBox(_findCurrent.path) toView:nil]];
        if (NSIntersectsRect(hit, frame)) _findBelow = YES;
        else if (NSIntersectsRect(hit, NSMakeRect(frame.origin.x, NSMinY(area) + 8, width, 34))) _findBelow = NO;
    }
    // Keep the field still while the query is being refined.
    if (_findBelow && area.size.height > 90) frame.origin.y = NSMinY(area) + 8;
    frame = [_findPanel constrainFrameRect:frame toScreen:self.window.screen];
    if (!NSEqualRects(frame, _findPanel.frame)) [_findPanel setFrame:frame display:YES];
    [_findPanel layoutField];
}
- (void)drawFind {
    if (!_findPanel || !_canvas || ![self maySubmitFrame]) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _findTop = _port.top();
    _findCurrent.frame = _findOthers.frame = self.bounds;
    _findCurrent.contentsScale = _findOthers.contentsScale = self.window.backingScaleFactor ?: 1;
    CGMutablePathRef active = CGPathCreateMutable(), other = CGPathCreateMutable();
    if (_find && !_findBusy && !_find->hits.empty()) {
        const auto &hits = _find->hits;
        const int64_t first = _port.top() * _port.cols, last = first + _port.cols * _port.rows;
        const auto frame = _canvas.frame;
        const CGFloat w = frame.size.width / _port.cols, h = frame.size.height / _port.rows;
        const auto limit = hits.starts.before(last);
        for (auto i = hits.ends.before(first); i < limit; ++i) {
            const auto hit = hits[i];
            auto path = i == _find->current ? active : other;
            auto pos = std::max(first, hit.start) - first, end = std::min(last, hit.end) - first;
            while (pos < end) {
                const auto x = pos % _port.cols, y = pos / _port.cols;
                const auto n = std::min(end - pos, _port.cols - x);
                auto drawn = n;
                if (pos + n < end) {
                    // A wide glyph wrapping at the right edge may leave
                    // one unused cell at the end of the preceding row.
                    auto wrap = ichor_wrap_columns(_port.handle, _port.ordinal(_port.top() + y), 0);
                    if (wrap) drawn = std::min<int64_t>(n, wrap - 1 - x);
                }
                if (drawn > 0) {
                    CGRect box = CGRectMake(frame.origin.x + x*w, frame.origin.y + y*h, drawn*w, h);
                    CGPathAddRect(path, nullptr, CGRectInset(box, MIN(0.5, w/4), MIN(0.5, h/4)));
                }
                pos += n;
            }
        }
    }
    _findCurrent.path = CGPathIsEmpty(active) ? nil : active;
    _findOthers.path = CGPathIsEmpty(other) ? nil : other;
    CGPathRelease(active);
    CGPathRelease(other);
    [CATransaction commit];
    [self positionFind];
}
- (void)scheduleFind:(NSTimeInterval)delay {
    if (_findScheduled) return;
    _findScheduled = YES;
    __weak IchorView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        IchorView *view = weakSelf;
        if (!view) return;
        view->_findScheduled = NO;
        [view runFind];
    });
}
- (void)runFind {
    if (!_find || !_find->active() || (!_findDirty && !_findBusy && !_findSteps)) return;
    if (_findDirty) {
        _find->changed(_port);
        _findDirty = NO;
        _findBusy = YES;
    }
    // Never move a Blood handle to a worker thread. Yield to input, PTY
    // drains and frame submissions between short batches of history rows.
    if (_findBusy) {
        const auto deadline = CACurrentMediaTime() + 0.003;
        while (!_find->scan(_port, 16)) {
            if (CACurrentMediaTime() >= deadline) { [self scheduleFind:0.001]; return; }
        }
        _findBusy = NO;
    }
    _find->choose(_port, _findSteps, _findReveal || _findSteps);
    _findReveal = NO;
    _findSteps = 0;
    size_t n = _find->hits.size();
    _findPanel.counter.stringValue = n ? [NSString stringWithFormat:@"%zu/%zu", _find->current + 1, n] : @"0";
    [self drawFind];
    [self invalidateFrame];
}
- (void)refreshFind {
    if (!_find || !_find->active()) return;
    if (!_find->compatible(_port)) {
        // Invalidate immediately, even if a live resize returns to the old
        // dimensions before the next coalesced search.
        _find->changed(_port);
        _findDirty = NO;
        _findReveal = _findBusy = YES;
        [self drawFind];
    } else _findDirty = YES;
    [self scheduleFind:0.10];
}
- (void)searchFor:(NSString *)query exact:(BOOL)exact {
    if (_find && _find->active()) _find->restore(_port);
    _findQuery = [query copy];
    _findExact = exact;
    _find = std::make_unique<ichor::Find>();
    _find->begin(_port, query, exact);
    _findSteps = 0;
    _findDirty = NO;
    _findBusy = _findReveal = _find->active();
    _findPanel.counter.stringValue = _findBusy ? @"…" : @"";
    [self drawFind];
    [self invalidateFrame];
    if (_findBusy) [self scheduleFind:0.045];
}
- (void)stepFind:(int)delta {
    if (!_find || !_find->active()) { [_findPanel.field selectText:nil]; return; }
    _findSteps += delta;
    [self runFind];
}
- (void)dismissFind:(BOOL)restore {
    if (!_findPanel) return;
    IchorFindPanel *panel = _findPanel;
    _findPanel = nil;
    panel.dismiss = nil;
    _lastMatch.reset();
    if (_find && _find->active() && _find->compatible(_port)) {
        if (!_findBusy) _lastMatch = _find->cursor;
        _lastGeneration = _port.state.generation;
        _lastColumns = _port.cols;
        _lastRows = _port.rows;
        if (restore) _find->restore(_port);
    }
    _find.reset();
    [_findOthers removeFromSuperlayer];
    [_findCurrent removeFromSuperlayer];
    _findOthers = _findCurrent = nil;
    [panel.parentWindow removeChildWindow:panel];
    [panel orderOut:nil];
    if (restore && self.window && !self.isHiddenOrHasHiddenAncestor) {
        [self.window makeKeyWindow];
        [self.window makeFirstResponder:self.inputTarget ?: self];
    }
    [self invalidateFrame];
}
- (void)performFindAction:(NSInteger)action russian:(BOOL)ru {
    if (action == NSTextFinderActionHideFindInterface) { [self dismissFind:YES]; return; }
    if (action != NSTextFinderActionShowFindInterface && action != NSTextFinderActionNextMatch &&
        action != NSTextFinderActionPreviousMatch && action != NSTextFinderActionSetSearchString) return;
    if (!self.window || self.isHiddenOrHasHiddenAncestor) return;
    if (_findPanel) { [_findPanel findAction:action]; return; }
    if (action == NSTextFinderActionSetSearchString && self.hasSelection) _findQuery = self.selectedText;
    _findBelow = NO;
    _findPanel = [[IchorFindPanel alloc] initWithRussian:ru matchCase:_findExact];
    __weak IchorView *weakSelf = self;
    _findPanel.search = ^(NSString *q, BOOL exact) { [weakSelf searchFor:q exact:exact]; };
    _findPanel.step = ^(int delta) { [weakSelf stepFind:delta]; };
    _findPanel.dismiss = ^(BOOL restore) { [weakSelf dismissFind:restore]; };
    _findOthers = [CAShapeLayer layer];
    _findOthers.fillColor = [NSColor colorWithWhite:1 alpha:0.16].CGColor;
    _findCurrent = [CAShapeLayer layer];
    _findCurrent.fillColor = [NSColor colorWithWhite:1 alpha:0.28].CGColor;
    _findCurrent.strokeColor = [NSColor colorWithWhite:1 alpha:0.9].CGColor;
    [self.layer addSublayer:_findOthers];
    [self.layer addSublayer:_findCurrent];
    _findPanel.field.stringValue = _findQuery ?: @"";
    [self searchFor:_findPanel.field.stringValue exact:_findExact];
    [self.window addChildWindow:_findPanel ordered:NSWindowAbove];
    [_findPanel makeKeyAndOrderFront:nil];
    [_findPanel.field selectText:nil];
    if (action == NSTextFinderActionNextMatch || action == NSTextFinderActionPreviousMatch) {
        if (_find && _lastGeneration == _port.state.generation && _lastColumns == _port.cols && _lastRows == _port.rows)
            _find->cursor = _lastMatch;
        [self stepFind:action == NSTextFinderActionNextMatch ? 1 : -1];
    }
}

- (NSData *)checkpoint {
    auto data = ichor::checkpoint(_port, _modes);
    return [NSData dataWithBytes:data.data() length:data.size()];
}
- (BOOL)bracketedPaste { return _port.state.bracketed_paste != 0; }
- (BOOL)reportsMouse { return (_modes & 7) && !_port.offset; }
- (NSString *)row:(int64_t)line through:(unsigned)x {
    auto reader = _port;
    reader.anchor = {line, 0};
    reader.tip = {line, x};
    reader.selecting = true;
    auto s = reader.text();
    return s.empty() ? @"" : [[NSString alloc] initWithBytes:s.data() length:s.size() * 4
                                                   encoding:NSUTF32LittleEndianStringEncoding] ?: @"";
}
- (NSArray<NSString *> *)rowsForFooter:(BOOL)footer {
    ichor_IchorView v = {};
    if (!ichor_active_view(_port.handle, &v)) return @[];
    NSMutableArray *rows = [NSMutableArray array];
    unsigned end = std::min(v.rows, std::max(14u, v.cursor_y + 6));
    for (unsigned i = 0; i < v.rows; ++i) {
        if (footer && (i + 14 < end || (i >= end && i + 5 < v.rows))) continue;
        [rows addObject:[self row:int64_t(_port.state.archived) + i through:v.cols - 1]];
    }
    return rows;
}
- (NSArray<NSString *> *)liveRows { return [self rowsForFooter:NO]; }
- (NSArray<NSString *> *)footerRows { return [self rowsForFooter:YES]; }

- (NSPoint)cellUnder:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    return NSMakePoint(std::clamp(floor(p.x * _port.cols / MAX(1, _canvas.frame.size.width)), 0., _port.cols - 1.),
                       std::clamp(floor(p.y * _port.rows / MAX(1, _canvas.frame.size.height)), 0., _port.rows - 1.));
}
- (NSString *)explicitLinkAtEvent:(NSEvent *)event {
    NSPoint p = [self cellUnder:event];
    uint8_t url[2048];
    auto n = ichor_link(_port.handle, _port.ordinal(_port.top() + int64_t(p.y)), uint32_t(p.x), url, sizeof url);
    if (!n) return nil;
    NSString *link = [[NSString alloc] initWithBytes:url length:n encoding:NSUTF8StringEncoding];
    if (!link || [link rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
    return link;
}
- (NSString *)linkAtEvent:(NSEvent *)event {
    NSPoint p = [self cellUnder:event];
    int64_t line = _port.top() + int64_t(p.y);
    // Resolve a wrapped URL even when its scheme is on a previous row.
    // Bound the lookup on very long single-line logs.
    auto reader = _port;
    auto start = line, end = line;
    auto radius = std::max(1u, 4096u / _port.cols);
    for (unsigned i = 0; i < radius && start > reader.first() &&
         ichor_soft_wrapped(reader.handle, reader.ordinal(start)); ++i) --start;
    for (unsigned i = 0; i < radius && end + 1 < int64_t(reader.state.archived) + reader.rows &&
         ichor_soft_wrapped(reader.handle, reader.ordinal(end + 1)); ++i) ++end;
    reader.anchor = {start, 0};
    reader.tip = {end, reader.cols - 1};
    reader.selecting = true;
    auto string = [&]() -> NSString * {
        auto text = reader.text();
        return text.empty() ? @"" : [[NSString alloc] initWithBytes:text.data() length:text.size() * 4
            encoding:NSUTF32LittleEndianStringEncoding];
    };
    NSString *row = string();
    if (!row.length) return nil;
    reader.tip = {line, (unsigned)p.x};
    NSUInteger length = string().length;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
            @"(?:https?://|localhost:|127\\.0\\.0\\.1:)[^\\s<>\"'\\x60]+" options:NSRegularExpressionCaseInsensitive error:nil];
    });
    for (NSTextCheckingResult *match in [pattern matchesInString:row options:0 range:NSMakeRange(0,row.length)]) {
        if (length && NSLocationInRange(length-1, match.range)) {
            NSString *url = [row substringWithRange:match.range];
            return [url stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@".,;:!?)]}"]];
        }
    }
    return nil;
}
- (void)sendMouse:(NSEvent *)event button:(int)button release:(BOOL)release {
    if (!self.sendInput || !self.reportsMouse) return;
    NSPoint p = [self cellUnder:event];
    NSData *bytes = ichor::mouseBytes(button, release, (int)p.x, (int)p.y, event.modifierFlags, _modes & 8);
    if (bytes.length) self.sendInput(bytes);
}
- (BOOL)track:(NSEvent *)event {
    return self.reportsMouse && !(event.modifierFlags & (NSEventModifierFlagOption | NSEventModifierFlagShift));
}
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self.inputTarget ?: self];
    _echoRevision = 0;
    _lastImmediate = _remainder = 0;
    if ([self track:event]) {
        int button = event.buttonNumber == 1 ? 2 : (event.buttonNumber == 2 ? 1 : 0);
        _pressed |= 1u << button;
        [self sendMouse:event button:button release:NO];
        return;
    }
    NSPoint p = [self cellUnder:event];
    _port.begin(p.x, p.y, (unsigned)event.clickCount, event.modifierFlags & NSEventModifierFlagShift);
    [self invalidateFrame];
}
- (void)mouseUp:(NSEvent *)event {
    int button = event.buttonNumber == 1 ? 2 : (event.buttonNumber == 2 ? 1 : 0);
    if (_pressed & (1u << button)) [self sendMouse:event button:button release:YES];
    _pressed &= ~(1u << button);
}
- (void)rightMouseDown:(NSEvent *)e { [self mouseDown:e]; }
- (void)rightMouseDragged:(NSEvent *)e { [self mouseDragged:e]; }
- (void)rightMouseUp:(NSEvent *)e { [self mouseUp:e]; }
- (void)otherMouseDown:(NSEvent *)e { [self mouseDown:e]; }
- (void)otherMouseDragged:(NSEvent *)e { [self mouseDragged:e]; }
- (void)otherMouseUp:(NSEvent *)e { [self mouseUp:e]; }
- (void)mouseMoved:(NSEvent *)event {
    if ((_modes & 4) && [self track:event] && NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds))
        [self sendMouse:event button:35 release:NO];
}
- (void)mouseDragged:(NSEvent *)event {
    if (_pressed) {
        if (_modes & 6) [self sendMouse:event button:32 + __builtin_ctz(_pressed) release:NO];
        return;
    }
    NSPoint raw = [self convertPoint:event.locationInWindow fromView:nil];
    if (raw.y < 0 || raw.y >= self.bounds.size.height) _port.scroll(raw.y < 0 ? 1 : -1);
    NSPoint p = [self cellUnder:event];
    if (_port.anchored) _port.begin(p.x, p.y, 1, true);
    [self invalidateFrame];
}
- (void)scrollWheel:(NSEvent *)event {
    _echoRevision = 0;
    _lastImmediate = 0;
    const BOOL precise = event.hasPreciseScrollingDeltas, reports = [self track:event];
    const auto phase = event.phase | event.momentumPhase;
    const bool ended = phase & (NSEventPhaseEnded | NSEventPhaseCancelled);
    if ((phase & (NSEventPhaseBegan | NSEventPhaseMayBegin)) ||
        _wheelReports != reports || _wheelPrecise != precise) _remainder = 0;
    _wheelReports = reports;
    _wheelPrecise = precise;

    // A host forwarding to its display must never receive the same event
    // back through the responder chain.
    const CGFloat dx = event.scrollingDeltaX, dy = event.scrollingDeltaY;
    if (!std::isfinite(dy) || (phase & NSEventPhaseCancelled)) { _remainder = 0; return; }
    if (fabs(dx) > fabs(dy)) {
        if (ended) _remainder = 0;
        if (!self.inputTarget) [super scrollWheel:event];
        return;
    }

    // Accumulate signed pixels, including small reversals. Host margins
    // below the last complete row are outside the scrollable grid.
    const CGFloat gridHeight = _canvas.frame.size.height;
    const CGFloat cell = gridHeight > 0 ? gridHeight / _port.rows : (_cellSize.height ?: 19);
    const CGFloat unit = precise ? MAX(1, cell) : 1;
    const CGFloat distance = _remainder + (precise ? dy : dy * 3);
    const int n = int(std::clamp(distance / unit, -1000000., 1000000.));
    _remainder = ended ? 0 : fmod(distance, unit);
    if (n && reports) {
        for (int i = 0; i < std::min(32, abs(n)); ++i) [self sendMouse:event button:n > 0 ? 64 : 65 release:NO];
    } else if (n) {
        const auto before = _port.offset;
        _port.scroll(n);
        if (_port.offset != before) [self invalidateFrame];
    }
}
- (void)followOutput {
    _remainder = 0;
    if (!_port.offset && !_port.anchored) return;
    _port.follow();
    [self invalidateFrame];
}
- (BOOL)hasSelection { return _port.selecting; }
- (NSString *)selectedText {
    auto text = _port.text();
    return text.empty() ? @"" : [[NSString alloc] initWithBytes:text.data()
        length:text.size() * sizeof(char32_t) encoding:NSUTF32LittleEndianStringEncoding] ?: @"";
}
- (void)selectAll:(id)sender { _port.all(); [self invalidateFrame]; }
- (void)copy:(id)sender {
    NSString *text = self.selectedText;
    if (!text.length) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
}

- (void)sendString:(NSString *)text {
    if (!text.length || !self.sendInput) return;
    [self followOutput];
    [self sendKeyboardInput:[text dataUsingEncoding:NSUTF8StringEncoding]];
}
- (void)paste:(id)sender {
    if (self.inputTarget) { [self tryInputAction:@selector(paste:)]; return; }
    NSString *s = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    [self pasteString:s];
}
- (void)pasteString:(NSString *)s {
    if (!s.length || s.length > (1 << 20)) { NSBeep(); return; }
    // A pasted ESC or C1 CSI must never terminate a bracketed paste.
    NSMutableCharacterSet *invalid = [NSMutableCharacterSet characterSetWithRange:NSMakeRange(0, 32)];
    [invalid addCharactersInRange:NSMakeRange(127, 33)];
    [invalid removeCharactersInString:@"\t\r\n"];
    if ([s rangeOfCharacterFromSet:invalid].location != NSNotFound) {
        s = [[s componentsSeparatedByCharactersInSet:invalid] componentsJoinedByString:@""];
        // An empty paste must not drop the current selection or scroll position.
        if (!s.length) return;
    }
    s = [[s stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
         stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    if (_port.state.bracketed_paste) {
        [self sendString:[NSString stringWithFormat:@"\033[200~%@\033[201~", s]];
    } else {
        if ([s containsString:@"\n"]) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"Paste multiple lines?";
            alert.informativeText = @"This program may execute pasted lines immediately.";
            [alert addButtonWithTitle:@"Cancel"];
            [alert addButtonWithTitle:@"Paste"];
            if ([alert runModal] != NSAlertSecondButtonReturn) return;
        }
        [self sendString:[s stringByReplacingOccurrencesOfString:@"\n" withString:@"\r"]];
    }
}
- (void)tryInputAction:(SEL)action {
    NSView *target = self.inputTarget;
    if (target) [NSApp sendAction:action to:target from:self];
}
- (BOOL)handleFindKey:(NSEvent *)event russian:(BOOL)ru {
    // Only the focused pane may claim the shortcut, even in a host with
    // multiple terminals and editors sharing a window.
    if (!self.window.isKeyWindow || self.window.firstResponder != (self.inputTarget ?: self)) return NO;
    const auto flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                               NSEventModifierFlagOption | NSEventModifierFlagControl);
    if (event.keyCode == kVK_ANSI_F && flags == NSEventModifierFlagCommand) {
        [self performFindAction:NSTextFinderActionShowFindInterface russian:ru];
        return YES;
    }
    if (event.keyCode == kVK_ANSI_G &&
        (flags == NSEventModifierFlagCommand || flags == (NSEventModifierFlagCommand | NSEventModifierFlagShift))) {
        [self performFindAction:(flags & NSEventModifierFlagShift) ? NSTextFinderActionPreviousMatch :
            NSTextFinderActionNextMatch russian:ru];
        return YES;
    }
    return NO;
}
- (BOOL)handleEditingKey:(NSEvent *)event {
    const char key = ichor::editingKey(event);
    if (!key || !self.window.isKeyWindow || self.window.firstResponder != (self.inputTarget ?: self)
        || self.hasMarkedText) return NO;
    switch (key) {
        case 'a': [self selectAll:nil]; return YES;
        case 'c': [self copy:nil]; return YES;
        // The host may accept files and images as well as text.
        case 'v': [self paste:nil]; return YES;
    }
    return NO;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (!self.inputTarget && ([self handleEditingKey:event] ||
        [self handleFindKey:event russian:[NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"]]))
        return YES;
    if (!self.inputTarget && self.window.firstResponder == self &&
        (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
                                NSEventModifierFlagOption | NSEventModifierFlagShift)) == NSEventModifierFlagCommand) {
        switch (event.keyCode) {
            case kVK_ANSI_Q: case kVK_ANSI_W: [self.window performClose:nil]; return YES;
            case kVK_UpArrow: _port.scroll(100000); [self invalidateFrame]; return YES;
            case kVK_DownArrow: [self followOutput]; return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
- (void)keyDown:(NSEvent *)event {
    if (event.modifierFlags & NSEventModifierFlagCommand) {
        if (event.keyCode == kVK_UpArrow) { _port.scroll(100000); [self invalidateFrame]; return; }
        if (event.keyCode == kVK_DownArrow) { [self followOutput]; return; }
        // The host has already offered the shortcut to its menus.
        if (!self.inputTarget && ![self performKeyEquivalent:event]) [super keyDown:event];
        return;
    }
    if (self.hasMarkedText) { [(self.inputTarget ?: self) interpretKeyEvents:@[event]]; return; }
    if ((event.modifierFlags & NSEventModifierFlagShift) &&
        (event.keyCode == kVK_PageUp || event.keyCode == kVK_PageDown)) {
        _port.scroll((event.keyCode == kVK_PageUp ? 1 : -1) * std::max(1, int(_port.rows) - 1));
        [self invalidateFrame];
        return;
    }
    NSData *bytes = ichor::keyBytes(event, _port.state.application_cursor, (_modes >> 8) & 31);
    if (bytes) {
        [self followOutput];
        [self sendKeyboardInput:bytes];
    } else {
        [(self.inputTarget ?: self) interpretKeyEvents:@[event]];
    }
}

// Composition stays outside the PTY until the input method commits.
- (void)insertText:(id)value replacementRange:(NSRange)range {
    [self unmarkText];
    [self sendString:[value isKindOfClass:NSAttributedString.class] ? [value string] : value];
}
- (void)doCommandBySelector:(SEL)selector {
    if (selector == @selector(insertNewline:)) [self sendString:@"\r"];
    else if (selector == @selector(deleteBackward:)) [self sendString:@"\177"];
    else if (selector == @selector(insertTab:)) [self sendString:@"\t"];
    else if (selector == @selector(cancelOperation:)) [self unmarkText];
}
- (NSRect)cursorRect {
    NSPoint p = _grid.cursor;
    CGFloat w = self.bounds.size.width / _port.cols, h = self.bounds.size.height / _port.rows;
    return NSMakeRect(p.x*w, p.y*h, w, h);
}
- (void)setMarkedText:(id)value selectedRange:(NSRange)selected replacementRange:(NSRange)replacement {
    NSString *s = [value isKindOfClass:NSAttributedString.class] ? [value string] : value;
    if (!s.length) { [self unmarkText]; return; }
    if (!_composition) {
        _composition = [NSTextField labelWithString:@""];
        _composition.font = [NSFont monospacedSystemFontOfSize:14 weight:NSFontWeightRegular];
        _composition.textColor = NSColor.whiteColor;
        _composition.drawsBackground = YES;
        _composition.backgroundColor = NSColor.darkGrayColor;
        [self addSubview:_composition];
    }
    _composition.stringValue = s;
    _markedSelection = selected;
    [_composition sizeToFit];
    NSRect r = self.cursorRect;
    [_composition setFrameOrigin:NSMakePoint(MAX(0,MIN(r.origin.x,self.bounds.size.width-_composition.frame.size.width)), r.origin.y)];
}
- (void)unmarkText { [_composition removeFromSuperview]; _composition = nil; }
- (BOOL)hasMarkedText { return _composition != nil; }
- (NSRange)markedRange { return _composition ? NSMakeRange(0,_composition.stringValue.length) : NSMakeRange(NSNotFound,0); }
- (NSRange)selectedRange { return _composition ? _markedSelection : NSMakeRange(0,0); }
- (NSArray *)validAttributesForMarkedText { return @[]; }
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual {
    if (!_composition || range.location > _composition.stringValue.length ||
        range.length > _composition.stringValue.length - range.location) return nil;
    if (actual) *actual = range;
    return [[NSAttributedString alloc] initWithString:[_composition.stringValue substringWithRange:range]];
}
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
    if (actual) *actual = range;
    return [self.window convertRectToScreen:[self convertRect:self.cursorRect toView:nil]];
}
@end
