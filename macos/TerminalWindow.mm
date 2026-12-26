#import "Standalone.h"
#import "AppPTY.h"
#import "IchorView.h"
#import <Carbon/Carbon.h>
#include <libproc.h>
#include <algorithm>
#include <cmath>

static NSString *local(NSString *en, NSString *ru) {
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"] ? ru : en;
}

// The single-shell lab treats Command-Q as closing its one pane. Here the
// application owns quit and must first check the other tabs.
@interface IchorPane : IchorView
@end

@implementation IchorPane
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
                                                       NSEventModifierFlagOption | NSEventModifierFlagShift);
    if (flags == NSEventModifierFlagCommand && event.keyCode == kVK_ANSI_Q) {
        [NSApp terminate:self];
        return YES;
    }
    if (flags == NSEventModifierFlagCommand && self.window.firstResponder == self) {
        static const unsigned short digits[] = {kVK_ANSI_1,kVK_ANSI_2,kVK_ANSI_3,kVK_ANSI_4,
                                                kVK_ANSI_5,kVK_ANSI_6,kVK_ANSI_7,kVK_ANSI_8,kVK_ANSI_9};
        for (NSUInteger i = 0; i < std::size(digits); ++i) {
            if (event.keyCode != digits[i]) continue;
            NSWindowTabGroup *group = self.window.tabGroup;
            NSArray<NSWindow *> *tabs = group.windows;
            if (tabs.count < 2 || (i != 8 && i >= tabs.count)) break;
            group.selectedWindow = i == 8 ? tabs.lastObject : tabs[i];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
@end

static NSString *shellTitle(NSString *raw) {
    // Terminal-supplied text is only a label. Never resolve it as a path or
    // forward it to the other tabs. Discard controls and bidi formatting.
    NSMutableString *text = [NSMutableString string];
    NSCharacterSet *skip = NSCharacterSet.controlCharacterSet;
    [raw enumerateSubstringsInRange:NSMakeRange(0, raw.length)
                           options:NSStringEnumerationByComposedCharacterSequences
                        usingBlock:^(NSString *part, NSRange, NSRange, BOOL *stop) {
        if (text.length + part.length > 96) { *stop = YES; return; }
        if ([part rangeOfCharacterFromSet:skip].location == NSNotFound &&
            [part rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound)
            [text appendString:part];
    }];
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

@implementation IchorWindow {
    NSString *_initialDirectory, *_defaultTitle;
    CGSize _cell;
    NSUInteger _cols, _rows;
    BOOL _stopped, _closing, _failed;
}

- (instancetype)initWithShell:(NSString *)shell directory:(NSString *)folder
                    pointSize:(CGFloat)points frame:(NSRect)frame error:(NSError **)error {
    const auto mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                      NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable;
    if (!(self = [super initWithContentRect:frame styleMask:mask backing:NSBackingStoreBuffered defer:NO]))
        return nil;
    self.releasedWhenClosed = NO;
    self.restorable = NO;
    self.tabbingIdentifier = @"art.nekyia.ichor.terminal";
    self.tabbingMode = NSWindowTabbingModeDisallowed;
    self.titlebarAppearsTransparent = YES;
    self.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.backgroundColor = NSColor.blackColor;
    self.contentMinSize = NSMakeSize(360, 180);
    _initialDirectory = [folder copy];
    _defaultTitle = [NSString stringWithFormat:@"%@  —  %@", folder.lastPathComponent, shell.lastPathComponent];
    self.title = _defaultTitle;
    _terminal = [[IchorPane alloc] initWithColumns:100 rows:30 history:10000];
    if (_terminal) {
        [self.contentView addSubview:_terminal];
        [_terminal setAccessibilityLabel:local(@"Terminal", @"Терминал")];
        [self setTextSize:points];
    }
    if (!_terminal || !_cols || ![_terminal prepareDisplay]) {
        if (error) *error = [NSError errorWithDomain:@"art.nekyia.ichor" code:1
            userInfo:@{NSLocalizedDescriptionKey:local(@"Unable to initialize the Metal display.",
                                                       @"Не удалось запустить отрисовку Metal.")}];
        return nil;
    }
    _session = [[IchorPTY alloc] initWithShell:shell directory:folder columns:_cols rows:_rows error:error];
    if (!_session) return nil;
    __weak IchorWindow *weakWindow = self;
    _terminal.sendInput = ^(NSData *data) {
        if (![weakWindow.session writeInput:data]) NSBeep();
    };
    _terminal.titleChanged = ^(NSString *raw) {
        IchorWindow *window = weakWindow;
        if (!window) return;
        NSString *title = shellTitle(raw);
        window.title = title.length ? title : window->_defaultTitle;
    };
    _terminal.renderFailed = ^{ [weakWindow displayFailed]; };
    _session.output = ^(NSData *data) {
        IchorWindow *window = weakWindow;
        if (window && ![window.terminal feed:data]) [window displayFailed];
    };
    _session.didExit = ^(int status) {
        IchorWindow *window = weakWindow;
        if (!window || window->_stopped) return;
        if (status == 0) [window close];
        else {
            [window stop];
            window.title = [NSString stringWithFormat:local(@"Shell exited (%d)", @"Оболочка завершена (%d)"),status];
        }
    };
    self.delegate = self;
    self.initialFirstResponder = _terminal;
    return self;
}

- (void)showBeside:(IchorWindow *)anchor {
    if (anchor) {
        self.tabbingMode = NSWindowTabbingModeAutomatic;
        [anchor addTabbedWindow:self ordered:NSWindowAbove];
    } else {
        [self center];
        for (NSWindow *w in NSApp.orderedWindows) {
            if (w != self && [w isKindOfClass:IchorWindow.class] && w.isVisible) {
                NSPoint origin = NSMakePoint(NSMinX(w.frame) + 22, NSMaxY(w.frame) - 22);
                if (origin.x + NSWidth(self.frame) <= NSMaxX(w.screen.visibleFrame) &&
                    origin.y - NSHeight(self.frame) >= NSMinY(w.screen.visibleFrame))
                    [self setFrameTopLeftPoint:origin];
                break;
            }
        }
    }
    [self makeKeyAndOrderFront:nil];
    self.tabbingMode = NSWindowTabbingModeAutomatic;
    [self fitTerminal];
    [self makeFirstResponder:_terminal];
    [_session start];
}

- (void)setTextSize:(CGFloat)points {
    points = std::clamp(round(points), 10., 28.);
    NSFont *font = [NSFont monospacedSystemFontOfSize:points weight:NSFontWeightRegular];
    CGFloat scale = self.backingScaleFactor ?: 1;
    const CGFloat width = [@"M" sizeWithAttributes:@{NSFontAttributeName:font}].width;
    const CGSize cell = CGSizeMake(ceil(width * scale) / scale, ceil(font.ascender - font.descender + font.leading + 2));
    if (![_terminal configureFont:font cellSize:cell]) { [self displayFailed]; return; }
    _pointSize = points;
    _cell = cell;
    [self fitTerminal];
}

- (void)fitTerminal {
    if (_stopped || !_cell.width || !_cell.height) return;
    NSRect area = NSInsetRect(self.contentView.bounds, 14, 10);
    if (area.size.width < _cell.width || area.size.height < _cell.height) return;
    const NSUInteger cols = std::min(1024., floor(area.size.width / _cell.width));
    const NSUInteger rows = std::min(512., floor(area.size.height / _cell.height));
    // Align glyphs on physical pixels. Extra space stays below the last row.
    _terminal.frame = NSMakeRect(NSMinX(area), NSMaxY(area) - rows * _cell.height,
                                 cols * _cell.width, rows * _cell.height);
    if (_cols == cols && _rows == rows) return;
    if (![_terminal setColumns:cols rows:rows] || (_session && ![_session resizeColumns:cols rows:rows])) {
        [self displayFailed];
        return;
    }
    _cols = cols;
    _rows = rows;
}

- (NSString *)directory {
    struct proc_vnodepathinfo info = {};
    if (!_stopped && _session.pid > 1 &&
        proc_pidinfo(_session.pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof info) == sizeof info) {
        const char *p = info.pvi_cdir.vip_path;
        if (p[0] == '/' && memchr(p, 0, sizeof info.pvi_cdir.vip_path)) {
            NSString *dir = [NSFileManager.defaultManager stringWithFileSystemRepresentation:p length:strlen(p)];
            if (dir.length) return dir;
        }
    }
    return _initialDirectory;
}

- (void)newWindowForTab:(id)sender {
    [(IchorApp *)NSApp.delegate newWindowForTab:self];
}

- (void)windowDidResize:(NSNotification *)note { [self fitTerminal]; }
- (void)windowDidChangeBackingProperties:(NSNotification *)note { if (_pointSize) [self setTextSize:_pointSize]; }
- (void)windowDidBecomeKey:(NSNotification *)note { [self fitTerminal]; [_terminal updateFocus]; }
- (void)windowDidResignKey:(NSNotification *)note { [_terminal updateFocus]; }

- (void)displayFailed {
    if (_failed || !_session || _stopped) return;
    _failed = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_stopped || self->_closing) return;
        NSAlert *alert = [NSAlert new];
        alert.messageText = local(@"The terminal display stopped.", @"Терминал перестал отображаться.");
        alert.informativeText = local(@"The shell is still running. Closing the tab will end this session.",
                                      @"Оболочка ещё работает. Закрытие вкладки завершит сессию.");
        [alert addButtonWithTitle:local(@"Keep Open", @"Оставить")];
        [alert addButtonWithTitle:local(@"Close Tab", @"Закрыть вкладку")];
        [alert beginSheetModalForWindow:self completionHandler:^(NSModalResponse response) {
            if (response == NSAlertSecondButtonReturn) [self close];
        }];
    });
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (_stopped || !_session.busy) return YES;
    if (_closing || self.attachedSheet) return NO;
    _closing = YES;
    NSAlert *alert = [NSAlert new];
    alert.messageText = local(@"Close this terminal?", @"Закрыть терминал?");
    alert.informativeText = local(@"A foreground command may still be running. Closing ends this session.",
                                  @"В терминале может выполняться команда. Закрытие завершит сессию.");
    [alert addButtonWithTitle:local(@"Cancel", @"Отмена")];
    [alert addButtonWithTitle:local(@"Close", @"Закрыть")];
    [alert beginSheetModalForWindow:self completionHandler:^(NSModalResponse response) {
        self->_closing = NO;
        if (response == NSAlertSecondButtonReturn) [self close];
    }];
    return NO;
}

- (void)stop {
    if (_stopped) return;
    _stopped = YES;
    _terminal.sendInput = nil;
    _terminal.renderFailed = nil;
    _terminal.titleChanged = nil;
    [_session close];
}

- (void)windowWillClose:(NSNotification *)note {
    if (self.attachedSheet) [self endSheet:self.attachedSheet returnCode:NSAlertFirstButtonReturn];
    [self stop];
    if (self.onClose) self.onClose(self);
    self.onClose = nil;
}
@end
