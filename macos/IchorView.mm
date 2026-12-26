#import <QuartzCore/QuartzCore.h>
#import "IchorView.h"
#import "MetalGrid.h"
#import <MetalKit/MetalKit.h>
#import <Carbon/Carbon.h>
#include "Handoff.hpp"
#include "KeyEncoding.hpp"

// Blood handles and AppKit surfaces have the same main-thread lifetime.
static NSUInteger users;
@interface IchorView () <MTKViewDelegate>
@end

@implementation IchorView {
    MTKView *_canvas;
    MetalGrid *_grid;
    NSFont *_baseFont;
    CGSize _cellSize;
    ichor::Viewport _port;
    BOOL _registered, _drawPending;
    unsigned _inFlight;
    CFTimeInterval _echoUntil, _lastImmediate;
    CGFloat _remainder;
    uint32_t _modes;
    BOOL _focused;
    unsigned _pressed;
    CALayer *_rail;
    NSTextField *_composition;
    NSRange _markedSelection;
}

- (instancetype)initWithColumns:(NSUInteger)cols rows:(NSUInteger)rows history:(NSUInteger)history {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 9 * cols, 19 * rows)])) return nil;
    if (!NSThread.isMainThread || !cols || !rows || cols > 1024 || rows > 512 || history > 100000) return nil;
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
    _baseFont = font;
    _cellSize = size;
    [_grid configureFont:font cellSize:size];
    return [self setColumns:_port.cols rows:_port.rows];
}

- (BOOL)prepareDisplay {
    if (_canvas) return YES;
    CGFloat scale = self.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    _grid = [[MetalGrid alloc] initWithTerminal:_port.handle scale:scale];
    if (!_grid) return NO;
    if (_baseFont) [_grid configureFont:_baseFont cellSize:_cellSize];
    _grid.projectColor = _projectColor;
    _canvas = [[MTKView alloc] initWithFrame:self.bounds device:_grid.device];
    _canvas.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    _canvas.autoResizeDrawable = NO;
    _canvas.paused = YES;
    _canvas.preferredFramesPerSecond = self.window.screen.maximumFramesPerSecond ?: NSScreen.mainScreen.maximumFramesPerSecond ?: 60;
    _canvas.enableSetNeedsDisplay = YES;
    _canvas.delegate = self;
    [self addSubview:_canvas];
    [_rail removeFromSuperlayer];
    [self.layer addSublayer:_rail];
    return [self setColumns:_port.cols rows:_port.rows];
}

- (void)dealloc {
    _canvas.delegate = nil;
    if (_port.handle) ichor_destroy(_port.handle);
    if (_registered && --users == 0) blood_thread_leave();
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return !self.inputTarget; }
// The embedding control routes clicks, links, wheel events and drops.
- (NSView *)hitTest:(NSPoint)point { return !self.inputTarget && [super hitTest:point] ? self : nil; }
- (BOOL)hasScrollback { return !_port.state.alternate && _port.state.history_rows != 0; }
- (void)viewDidUnhide { [super viewDidUnhide]; [self invalidateFrame]; }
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
    [self invalidateFrame];
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (_grid && _port.cols && ![self setColumns:_port.cols rows:_port.rows]) [self failed];
}
- (void)failed { if (self.renderFailed) self.renderFailed(); }
- (void)invalidateFrame {
    if (!_canvas || !_port.rows || self.isHiddenOrHasHiddenAncestor) return;
    // The usual case stays on the live screen. Don't start a layer
    // transaction or touch the scroll indicator for every PTY packet.
    if (!_port.offset && _rail.hidden) {
        [_canvas setNeedsDisplay:YES];
        return;
    }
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
    [_canvas setNeedsDisplay:YES];
}
- (BOOL)setColumns:(NSUInteger)cols rows:(NSUInteger)rows {
    if (!cols || !rows || cols > 1024 || rows > 512) return NO;
    CGFloat scale = self.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    CGSize size = CGSizeMake(cols * lround((_cellSize.width ?: 9) * scale),
                             rows * lround((_cellSize.height ?: 19) * scale));
    if (size.width > 16384 || size.height > 16384) return NO;
    if (_grid) {
        if (![_grid resizeWidth:size.width height:size.height scale:scale]) return NO;
    } else if (!ichor_resize(_port.handle, (uint32_t)cols, (uint32_t)rows)) { return NO; }
    if (!_port.sync((uint32_t)cols, (uint32_t)rows)) return NO;
    if (_canvas && !CGSizeEqualToSize(_canvas.drawableSize, size)) {
        _canvas.drawableSize = size;
        self.needsLayout = YES;
    }
    [self invalidateFrame];
    return YES;
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}
- (void)drawInMTKView:(MTKView *)view {
    if (!_port.rows || self.isHiddenOrHasHiddenAncestor) return;
    // Keep AppKit responsive even when the GPU falls behind. The next
    // completion schedules one redraw of the newest grid, with no lost bytes.
    if (_inFlight >= 2) { _drawPending = YES; return; }
    id<CAMetalDrawable> drawable = view.currentDrawable;
    if (!drawable) return;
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
    ++_inFlight;
    BOOL submitted = [_grid render:drawable.texture drawable:drawable completion:^(BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            IchorView *view = weakSelf;
            if (!view) return;
            --view->_inFlight;
            if (!ok) { [view failed]; return; }
            if (view.firstFrame) {
                void (^ready)(void) = view.firstFrame;
                view.firstFrame = nil;
                ready();
            }
            if (view->_drawPending) { view->_drawPending = NO; [view invalidateFrame]; }
        });
    }] != nil;
    if (!submitted) { --_inFlight; [self failed]; }
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center removeObserver:self name:NSWindowDidBecomeKeyNotification object:nil];
    [center removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
    if (self.window) {
        for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [center addObserver:self selector:@selector(focusChanged:) name:name object:self.window];
    }
    [self updateFocus];
}
- (void)focusChanged:(NSNotification *)note { [self updateFocus]; }
- (void)updateFocus {
    BOOL focused = self.window.isKeyWindow && self.window.firstResponder == (self.inputTarget ?: self);
    if (_focused == focused) return;
    _focused = focused;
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
- (BOOL)feed:(NSData *)data {
    if (!data.length) return YES;
    if (!ichor_feed(_port.handle, (const uint8_t *)data.bytes, data.length) || !_port.sync(_port.cols, _port.rows)) return NO;
    _modes = ichor_input_modes(_port.handle);
    uint8_t buf[4096];
    auto count = ichor_drain_replies(_port.handle, buf, sizeof buf);
    if (count && self.sendInput) self.sendInput([NSData dataWithBytes:buf length:count]);
    count = ichor_drain_title(_port.handle, buf, sizeof buf);
    if (count && self.titleChanged) {
        NSString *value = [[NSString alloc] initWithBytes:buf length:count encoding:NSUTF8StringEncoding];
        if (value) self.titleChanged(value);
    }
    // Only the first packet after local typing needs the low-latency path.
    // Streamed builds and redraw bursts remain coalesced by AppKit.
    if (_echoUntil) {
        const auto now = CACurrentMediaTime();
        const bool recent = now < _echoUntil;
        _echoUntil = 0;
        if (recent && !_inFlight && !_port.offset && _canvas && self.window &&
            !self.isHiddenOrHasHiddenAncestor && (self.window.occlusionState & NSWindowOcclusionStateVisible) &&
            now - _lastImmediate >= 1. / MAX(1, _canvas.preferredFramesPerSecond)) {
            _lastImmediate = now;
            [_canvas draw];
            return YES;
        }
    }
    [self invalidateFrame];
    return YES;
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
    if ([self track:event]) {
        int button = event.buttonNumber == 1 ? 2 : (event.buttonNumber == 2 ? 1 : 0);
        _pressed |= 1u << button;
        [self sendMouse:event button:button release:NO];
        return;
    }
    NSPoint p = [self cellUnder:event];
    _remainder = 0;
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
    // In a host pane the responder chain can lead straight back to the
    // control that forwarded this event. Only standalone views may bubble it.
    if (fabs(event.scrollingDeltaX) > fabs(event.scrollingDeltaY)) {
        if (!self.inputTarget) [super scrollWheel:event];
        return;
    }
    CGFloat height = self.bounds.size.height / _port.rows;
    if (event.phase == NSEventPhaseBegan || _remainder * event.scrollingDeltaY < 0) _remainder = 0;
    _remainder += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1.0 / MAX(1, height) : 3.);
    int n = int(_remainder);
    _remainder -= n;
    if (n && [self track:event]) {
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
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (bytes.length) {
        _echoUntil = CACurrentMediaTime() + 0.050;
        self.sendInput(bytes);
    }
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
    s = [[s componentsSeparatedByCharactersInSet:invalid] componentsJoinedByString:@""];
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
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (!self.inputTarget && self.window.firstResponder == self &&
        (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
                                NSEventModifierFlagOption | NSEventModifierFlagShift)) == NSEventModifierFlagCommand) {
        switch (event.keyCode) {
            case kVK_ANSI_C: [self copy:nil]; return YES;
            case kVK_ANSI_V: [self paste:nil]; return YES;
            case kVK_ANSI_A: [self selectAll:nil]; return YES;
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
        if (bytes.length && self.sendInput) {
            _echoUntil = CACurrentMediaTime() + 0.050;
            self.sendInput(bytes);
        }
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
