// Offscreen AppKit probe. No PTY, application event loop or visible window.
// clang++ -std=c++17 -fobjc-arc -Imacos tests/find_panel.mm -framework AppKit -framework QuartzCore -o /tmp/ichor-find-panel
#import "FindPanel.h"
#include <cassert>
int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        IchorFindPanel *panel = [[IchorFindPanel alloc] initWithRussian:YES matchCase:NO];
        [panel layoutField];
        assert(!panel.visible && [panel.field.placeholderString isEqual:@"Найти"]);
        __block NSString *query = nil;
        __block BOOL exact = NO, escaped = NO;
        __block int position = 0;
        panel.search = ^(NSString *s, BOOL c) { query = s; exact = c; };
        panel.step = ^(int delta) { position += delta; };
        panel.dismiss = ^(BOOL restore) { escaped = restore; };
        assert([panel makeFirstResponder:panel.field]);
        [panel.field selectText:nil];
        NSTextView *editor = (NSTextView *)panel.firstResponder;
        assert([editor isKindOfClass:IchorFindEditor.class] && editor.isFieldEditor);
        [editor insertText:@"Привет 🌎" replacementRange:NSMakeRange(NSNotFound,0)];
        assert([query isEqual:@"Привет 🌎"] && !exact);
        [panel toggleCase:nil];
        assert(exact && [query isEqual:@"Привет 🌎"]);
        [editor doCommandBySelector:@selector(insertNewline:)];
        assert(position == 1);
        NSMenuItem *menu = [NSMenuItem new];
        menu.tag = NSFindPanelActionPrevious;
        [editor performFindPanelAction:menu];
        assert(position == 0);
        for (int i = 0; i < 2; ++i) {
            NSEvent *key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                modifierFlags:NSEventModifierFlagCommand | (i ? NSEventModifierFlagShift : 0) timestamp:0 windowNumber:0
                context:nil characters:@"g" charactersIgnoringModifiers:@"g" isARepeat:NO keyCode:kVK_ANSI_G];
            assert([panel performKeyEquivalent:key]);
            assert(position == 1 - i);
        }
        [editor doCommandBySelector:@selector(cancelOperation:)];
        assert(escaped && !panel.visible);
        puts("PASS: offline field editor, Unicode input, case toggle, Return, menu, Command-G, Shift-Command-G and Escape");
    }
}
