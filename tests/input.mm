#import "IchorView.h"
#include <cassert>
int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        IchorView *v = [[IchorView alloc] initWithColumns:24 rows:4 history:6];
        assert(v && [v prepareDisplay] && !v.hasSelection);
        assert([v feed:[@"é 京都 👩🏽‍💻" dataUsingEncoding:NSUTF8StringEncoding]]);
        [v selectAll:nil];
        assert(v.hasSelection && [v.selectedText hasPrefix:@"é 京都 👩🏽‍💻"]);
        NSFont *font = [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular];
        assert([v configureFont:font cellSize:CGSizeMake(8, 16)]);
        assert(![v configureFont:font cellSize:CGSizeZero]);
        assert([v.selectedText hasPrefix:@"é 京都 👩🏽‍💻"]);
        NSView *target = [NSView new];
        v.inputTarget = target;
        assert(![v hitTest:NSMakePoint(4, 4)]);
        v.inputTarget = nil;
        assert([v hitTest:NSMakePoint(4, 4)] == v);
        [v followOutput];
        assert(!v.hasSelection);
        NSMutableData *input=[NSMutableData data];
        v.sendInput = ^(NSData *bytes) { [input appendData:bytes]; };
        assert([v feed:[@"\033[?2004h\033[?1h" dataUsingEncoding:NSUTF8StringEncoding]]);
        [v pasteString:@"x\033[201~\r\n✓"];
        NSEvent *up = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"↑" charactersIgnoringModifiers:@"↑" isARepeat:NO keyCode:126];
        [v keyDown:up];
        assert([input isEqual:[@"\033[200~x[201~\n✓\033[201~\033OA" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert([v feed:[@"\033[?2004l\033[?1l" dataUsingEncoding:NSUTF8StringEncoding]]);
        [input setLength:0];
        [v keyDown:up];
        [v pasteString:@"京"];
        [(id<NSTextInputClient>)v setMarkedText:@"zhong" selectedRange:NSMakeRange(5,0) replacementRange:NSMakeRange(NSNotFound,0)];
        [(id<NSTextInputClient>)v insertText:@"中" replacementRange:NSMakeRange(NSNotFound,0)];
        assert([input isEqual:[@"\033[A京中" dataUsingEncoding:NSUTF8StringEncoding]]);
        [input setLength:0];
        __block NSString *title;
        v.titleChanged = ^(NSString *s) { title = s; };
        assert([v feed:[@"\033cparent\033]2;ICHOR\007\033[5n\033[?1049h\033[?1000;1006;2004h\033[32mα京都" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert([title isEqual:@"ICHOR"] && [input isEqual:[@"\033[0n" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert(v.reportsMouse && v.bracketedPaste && [v.footerRows.firstObject hasPrefix:@"α京都"]);
        NSData *frozen = v.checkpoint;
        [input setLength:0];
        title = nil;
        assert([v feed:frozen]);
        assert(!input.length && !title && v.reportsMouse && v.bracketedPaste);
        assert([v.liveRows.firstObject hasPrefix:@"α京都"]);
        assert([v feed:[@"\033[?1049l" dataUsingEncoding:NSUTF8StringEncoding]]);
        assert([v.liveRows.firstObject hasPrefix:@"parent"]);
        puts("PASS: screen handoff, primary and alternate rows, one reply and one title");
        puts("PASS: cursor mode, paste framing, embedded ESC, newline normalization and IME commit");
    }
}
