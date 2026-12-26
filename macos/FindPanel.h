#pragma once
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

// A child panel has its own field editor and key window. In particular, the
// embedding app's pane gestures and terminal key router never see its typing.
@interface IchorFindPanel : NSPanel <NSTextFieldDelegate, NSWindowDelegate>
@property(nonatomic, readonly) NSTextField *field;
@property(nonatomic, readonly) NSTextField *counter;
@property(nonatomic, readonly) BOOL exact;
@property(nonatomic, copy) void (^search)(NSString *, BOOL);
@property(nonatomic, copy) void (^step)(int);
@property(nonatomic, copy) void (^dismiss)(BOOL);
- (instancetype)initWithRussian:(BOOL)ru matchCase:(BOOL)exact;
- (void)findAction:(NSInteger)tag;
- (void)layoutField;
@end

// Keep the standard Edit menu targeted at this pane while editing the query.
@interface IchorFindEditor : NSTextView
@end

@implementation IchorFindEditor
- (void)performFindPanelAction:(id)sender {
    [(IchorFindPanel *)self.window findAction:[sender tag]];
}
- (void)performTextFinderAction:(id)sender { [self performFindPanelAction:sender]; }
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (item.action == @selector(performFindPanelAction:) || item.action == @selector(performTextFinderAction:))
        return item.tag >= NSTextFinderActionShowFindInterface && item.tag <= NSTextFinderActionPreviousMatch;
    return [super validateUserInterfaceItem:item];
}
@end

@implementation IchorFindPanel {
    IchorFindEditor *_editor;
    NSButton *_matchCase;
}

- (instancetype)initWithRussian:(BOOL)ru matchCase:(BOOL)exact {
    if (!(self = [super initWithContentRect:NSMakeRect(0,0,316,34) styleMask:NSWindowStyleMaskBorderless
                                    backing:NSBackingStoreBuffered defer:NO])) return nil;
    self.delegate = self;
    self.releasedWhenClosed = NO;
    self.opaque = NO;
    self.backgroundColor = NSColor.clearColor;
    self.hasShadow = YES;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.title = ru ? @"Поиск в терминале" : @"Find in Terminal";
    NSView *bar = self.contentView;
    bar.wantsLayer = YES;
    bar.layer.cornerRadius = 9;
    bar.layer.backgroundColor = [NSColor colorWithWhite:0.105 alpha:0.98].CGColor;
    bar.layer.borderWidth = 1;
    bar.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.21].CGColor;

    _field = [NSTextField textFieldWithString:@""];
    _field.placeholderString = ru ? @"Найти" : @"Find";
    [_field setAccessibilityLabel:self.title];
    _field.font = [NSFont systemFontOfSize:13];
    _field.drawsBackground = NO;
    _field.bezeled = NO;
    _field.bordered = NO;
    _field.focusRingType = NSFocusRingTypeNone;
    _field.usesSingleLineMode = YES;
    _field.delegate = self;
    [bar addSubview:_field];
    _counter = [NSTextField labelWithString:@""];
    _counter.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    _counter.textColor = NSColor.secondaryLabelColor;
    _counter.alignment = NSTextAlignmentRight;
    [_counter setAccessibilityLabel:ru ? @"Совпадения" : @"Matches"];
    [bar addSubview:_counter];

    auto button = ^NSButton *(int index, NSString *symbol, NSString *label, SEL action) {
        NSButton *b = [NSButton buttonWithTitle:@"" target:self action:action];
        b.frame = NSMakeRect(316 - 5 - (4 - index) * 24, 5, 24, 24);
        b.autoresizingMask = NSViewMinXMargin;
        b.bordered = NO;
        b.refusesFirstResponder = YES;
        b.toolTip = label;
        [b setAccessibilityLabel:label];
        if (symbol) {
            b.image = [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label]
                imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium]];
            b.contentTintColor = [NSColor colorWithWhite:0.85 alpha:1];
        }
        [bar addSubview:b];
        return b;
    };
    _matchCase = button(0, nil, ru ? @"Учитывать регистр" : @"Match case", @selector(toggleCase:));
    _matchCase.title = @"Aa";
    _matchCase.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    _matchCase.wantsLayer = YES;
    _matchCase.layer.cornerRadius = 5;
    _exact = exact;
    [self drawCase];
    button(1, @"chevron.up", ru ? @"Предыдущее  ⇧↩" : @"Previous  ⇧↩", @selector(previous:));
    button(2, @"chevron.down", ru ? @"Следующее  ↩" : @"Next  ↩", @selector(next:));
    button(3, @"xmark", ru ? @"Закрыть  Esc" : @"Close  Esc", @selector(cancelOperation:));
    return self;
}

- (void)layoutField {
    CGFloat right = NSMinX(_matchCase.frame) - 5;
    CGFloat width = ceil(_counter.intrinsicContentSize.width);
    if (width > right - 70) width = 0; // Keep the field editable in a narrow split.
    _counter.frame = NSMakeRect(right - width, 10, width, 14);
    _field.frame = NSMakeRect(10, 8, MAX(1, right - width - 15), 18);
}
- (id)windowWillReturnFieldEditor:(NSWindow *)sender toObject:(id)client {
    if (client != _field) return nil;
    if (!_editor) {
        _editor = [IchorFindEditor new];
        _editor.fieldEditor = YES;
        _editor.richText = NO;
        _editor.selectedTextAttributes = @{ NSBackgroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.25] };
        _editor.automaticQuoteSubstitutionEnabled = NO;
        _editor.automaticDashSubstitutionEnabled = NO;
        _editor.automaticTextReplacementEnabled = NO;
        _editor.automaticSpellingCorrectionEnabled = NO;
    }
    return _editor;
}
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)windowDidResignKey:(NSNotification *)note {
    if (self.dismiss) self.dismiss(NO);
}
- (void)controlTextDidChange:(NSNotification *)note { self.search(_field.stringValue, _exact); }
- (void)drawCase {
    _matchCase.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:_exact ? 0.24 : 0].CGColor;
    [_matchCase setAccessibilityValue:@(_exact)];
}
- (void)toggleCase:(id)sender {
    _exact = !_exact;
    [self drawCase];
    self.search(_field.stringValue, _exact);
    [self makeFirstResponder:_field];
}
- (void)previous:(id)sender { self.step(-1); }
- (void)next:(id)sender { self.step(1); }
- (void)cancelOperation:(id)sender { if (self.dismiss) self.dismiss(YES); }
- (void)performClose:(id)sender { [self cancelOperation:sender]; }
- (void)findAction:(NSInteger)tag {
    switch (tag) {
        case NSTextFinderActionShowFindInterface: [_field selectText:nil]; break;
        case NSTextFinderActionNextMatch: [self next:nil]; break;
        case NSTextFinderActionPreviousMatch: [self previous:nil]; break;
        case NSTextFinderActionHideFindInterface: [self cancelOperation:nil]; break;
    }
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (command == @selector(cancelOperation:)) { [self cancelOperation:nil]; return YES; }
    if (command == @selector(insertNewline:) || command == @selector(insertNewlineIgnoringFieldEditor:) ||
        command == @selector(insertLineBreak:)) {
        self.step((NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) ? -1 : 1);
        return YES;
    }
    return NO;
}
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    const auto flags = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                          NSEventModifierFlagOption | NSEventModifierFlagControl);
    if (flags == NSEventModifierFlagCommand || flags == (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
        if (e.keyCode == kVK_ANSI_G) { self.step((flags & NSEventModifierFlagShift) ? -1 : 1); return YES; }
        if (flags == NSEventModifierFlagCommand) {
            switch (e.keyCode) {
                case kVK_ANSI_F: [_field selectText:nil]; return YES;
                case kVK_ANSI_A: [_editor selectAll:nil]; return YES;
                case kVK_ANSI_C: [_editor copy:nil]; return YES;
                case kVK_ANSI_X: [_editor cut:nil]; return YES;
                case kVK_ANSI_V: [_editor pasteAsPlainText:nil]; return YES;
                case kVK_ANSI_W: [self cancelOperation:nil]; return YES;
            }
        }
    }
    return [super performKeyEquivalent:e];
}
@end
