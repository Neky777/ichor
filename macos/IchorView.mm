#import <QuartzCore/QuartzCore.h>
#import "IchorView.h"
#import "MetalGrid.h"
#import <MetalKit/MetalKit.h>
#import <Carbon/Carbon.h>
#include "Viewport.hpp"

// Blood handles and AppKit surfaces have the same main-thread lifetime.
static NSUInteger users;
@interface IchorView () <MTKViewDelegate, NSTextInputClient>
@end

@implementation IchorView {
    MTKView *_canvas;
    MetalGrid *_grid;
    NSFont *_baseFont;
    CGSize _cellSize;
    ichor::Viewport _port;
    BOOL _registered, _drawPending;
    unsigned _inFlight;
    CGFloat _remainder;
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
- (BOOL)feed:(NSData *)data {
    if (!data.length) return YES;
    if (!ichor_feed(_port.handle, (const uint8_t *)data.bytes, data.length) || !_port.sync(_port.cols, _port.rows)) return NO;
    [self invalidateFrame];
    return YES;
}

- (NSPoint)cellUnder:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    return NSMakePoint(std::clamp(floor(p.x * _port.cols / MAX(1, _canvas.frame.size.width)), 0., _port.cols - 1.),
                       std::clamp(floor(p.y * _port.rows / MAX(1, _canvas.frame.size.height)), 0., _port.rows - 1.));
}
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self.inputTarget ?: self];
    NSPoint p = [self cellUnder:event];
    _remainder = 0;
    _port.begin(p.x, p.y, (unsigned)event.clickCount, event.modifierFlags & NSEventModifierFlagShift);
    [self invalidateFrame];
}
- (void)mouseDragged:(NSEvent *)event {
    NSPoint raw = [self convertPoint:event.locationInWindow fromView:nil];
    if (raw.y < 0 || raw.y >= self.bounds.size.height) _port.scroll(raw.y < 0 ? 1 : -1);
    NSPoint p = [self cellUnder:event];
    if (_port.anchored) _port.begin(p.x, p.y, 1, true);
    [self invalidateFrame];
}
- (void)scrollWheel:(NSEvent *)event {
    if (fabs(event.scrollingDeltaX) > fabs(event.scrollingDeltaY)) { [super scrollWheel:event]; return; }
    if (!_port.state.history_rows && self.inputTarget) { [self.inputTarget scrollWheel:event]; return; }
    CGFloat height = self.bounds.size.height / _port.rows;
    if (event.phase == NSEventPhaseBegan || _remainder * event.scrollingDeltaY < 0) _remainder = 0;
    _remainder += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1.0 / MAX(1, height) : 3.);
    int n = int(_remainder);
    _remainder -= n;
    if (n) { _port.scroll(n); [self invalidateFrame]; }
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
    if (bytes.length) self.sendInput(bytes);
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
    if (self.inputTarget) { [self.inputTarget keyDown:event]; return; }
    if (event.modifierFlags & NSEventModifierFlagCommand) {
        if (![self performKeyEquivalent:event]) [super keyDown:event];
        return;
    }
    if (self.hasMarkedText) { [self interpretKeyEvents:@[event]]; return; }
    if ((event.modifierFlags & NSEventModifierFlagShift) &&
        (event.keyCode == kVK_PageUp || event.keyCode == kVK_PageDown)) {
        _port.scroll((event.keyCode == kVK_PageUp ? 1 : -1) * std::max(1, int(_port.rows) - 1));
        [self invalidateFrame];
        return;
    }
    NSString *key = nil;
    switch (event.keyCode) {
        case kVK_UpArrow: key = @"A"; break;
        case kVK_DownArrow: key = @"B"; break;
        case kVK_RightArrow: key = @"C"; break;
        case kVK_LeftArrow: key = @"D"; break;
        case kVK_Home: key = @"H"; break;
        case kVK_End: key = @"F"; break;
        case kVK_ForwardDelete: [self sendString:@"\033[3~"]; return;
        case kVK_PageUp: [self sendString:@"\033[5~"]; return;
        case kVK_PageDown: [self sendString:@"\033[6~"]; return;
        case kVK_Delete: [self sendString:@"\177"]; return;
        case kVK_Tab: [self sendString:event.modifierFlags & NSEventModifierFlagShift ? @"\033[Z" : @"\t"]; return;
        case kVK_Return: case kVK_ANSI_KeypadEnter: [self sendString:@"\r"]; return;
        case kVK_Escape: [self sendString:@"\033"]; return;
    }
    if (key) {
        unsigned modifier = 1 + !!(event.modifierFlags & NSEventModifierFlagShift)
                              + 2 * !!(event.modifierFlags & NSEventModifierFlagOption)
                              + 4 * !!(event.modifierFlags & NSEventModifierFlagControl);
        if (modifier > 1) [self sendString:[NSString stringWithFormat:@"\033[1;%u%@", modifier, key]];
        else [self sendString:[(_port.state.application_cursor ? @"\033O" : @"\033[") stringByAppendingString:key]];
    } else if (event.modifierFlags & NSEventModifierFlagControl) {
        [self sendString:event.characters];
    } else {
        [self interpretKeyEvents:@[event]];
    }
}

// Standalone composition lives outside the PTY until the input method commits.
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
