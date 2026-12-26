// Run from a logged-in graphical session. Only disposable /bin/sh children.
#import "Standalone.h"
#import "IchorView.h"
#import "AppPTY.h"
#import <Carbon/Carbon.h>
#include <unistd.h>
#include <csignal>

@interface TestApplication : NSApplication
@property (nonatomic) BOOL replied;
@end

@implementation TestApplication
- (void)replyToApplicationShouldTerminate:(BOOL)ok { self.replied = ok; }
@end

static bool until(BOOL (^ready)(void)) {
    const CFTimeInterval end = CACurrentMediaTime() + 4;
    do {
        if (ready()) return true;
        @autoreleasepool {
            NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:0.01];
            [NSRunLoop.mainRunLoop runUntilDate:limit];
            NSEvent *e;
            while ((e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:nil
                                              inMode:NSDefaultRunLoopMode dequeue:YES]))
                [NSApp sendEvent:e];
        }
    } while (CACurrentMediaTime() < end);
    return ready();
}

static BOOL shows(IchorWindow *window, NSString *token) {
    return [[window.terminal.liveRows componentsJoinedByString:@"\n"] containsString:token];
}

static void type(IchorWindow *window, NSString *command) {
    [window.terminal insertText:command replacementRange:NSMakeRange(NSNotFound, 0)];
}

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "app_window:%d: %s failed\n", __LINE__, #expr); return false; \
} } while (0)

static BOOL tabShortcut(IchorWindow *window, unichar digit, unsigned short code) {
    NSString *key = [NSString stringWithCharacters:&digit length:1];
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:window.windowNumber
        context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:code];
    return [window.terminal performKeyEquivalent:event];
}

static bool test(NSString *home, IchorApp *controller) {
    NSRect rect = NSMakeRect(0,0,720,392);
    IchorWindow *a = [[IchorWindow alloc] initWithShell:@"/bin/sh" directory:home
                                              pointSize:14 frame:rect error:nil];
    CHECK(a);
    [controller showWindow:a beside:nil];
    type(a, @"mkdir work && cd work && printf 'one-%s\\n' ready\r");
    CHECK(until(^BOOL { return shows(a,@"one-ready"); }));
    CHECK([a.directory.lastPathComponent isEqualToString:@"work"]);
    IchorWindow *b = [[IchorWindow alloc] initWithShell:@"/bin/sh" directory:a.directory
                                              pointSize:14 frame:rect error:nil];
    CHECK(b);
    [controller showWindow:b beside:a];
    CHECK(a.tabbedWindows.count == 2 && a.tabGroup == b.tabGroup);
    const pid_t left = a.session.pid, right = b.session.pid;
    CHECK(left > 1 && right > 1 && left != right);
    type(b, @"printf 'two-%s\\n' ready\r");
    CHECK(until(^BOOL { return shows(b,@"two-ready"); }));
    CHECK(!shows(a,@"two-ready") && !shows(b,@"one-ready"));
    [b.terminal performFindAction:NSTextFinderActionShowFindInterface russian:YES];
    CHECK(until(^BOOL { return b.childWindows.count > 0; }));
    [b.terminal performFindAction:NSTextFinderActionHideFindInterface russian:YES];
    CHECK(until(^BOOL { return b.childWindows.count == 0; }));
    [b setTextSize:18];
    CHECK(a.pointSize == 14 && b.pointSize == 18);
    [b setContentSize:NSMakeSize(844,432)];
    type(b, @"/bin/sh -c 'printf \"started-%s\\n\" job; read word; printf \"kept-%s\\n\" \"$word\"'\r");
    CHECK(until(^BOOL { return b.session.busy && shows(b,@"started-job"); }));
    CHECK(tabShortcut(b, '1', kVK_ANSI_1));
    CHECK(until(^BOOL { return a.tabGroup.selectedWindow == a; }));
    // Guard quit even when the foreground command is in an inactive tab.
    __block BOOL sawAlert = NO;
    NSTimer *cancel = [NSTimer timerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *timer) {
        if (NSApp.modalWindow) {
            sawAlert = YES;
            [NSApp stopModalWithCode:NSAlertFirstButtonReturn];
            [timer invalidate];
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:cancel forMode:NSModalPanelRunLoopMode];
    const auto reply = [controller applicationShouldTerminate:NSApp];
    [cancel invalidate];
    CHECK(sawAlert && reply == NSTerminateCancel && b.session.busy);
    CHECK(tabShortcut(a, '9', kVK_ANSI_9));
    CHECK(until(^BOOL { return b.tabGroup.selectedWindow == b; }));
    [b performClose:nil];
    CHECK(until(^BOOL { return b.attachedSheet != nil; }));
    [b endSheet:b.attachedSheet returnCode:NSAlertFirstButtonReturn];
    CHECK(until(^BOOL { return b.attachedSheet == nil; }));
    CHECK(b.session.pid == right && a.session.pid == left);
    type(b, @"alive\r");
    CHECK(until(^BOOL { return !b.session.busy && shows(b,@"kept-alive"); }));
    type(b, @"exit 0\r");
    CHECK(until(^BOOL { return !b.isVisible && kill(right,0) == -1 && errno == ESRCH; }));
    [a makeKeyAndOrderFront:nil];
    type(a, @"printf 'first-%s\\n' intact\r");
    CHECK(until(^BOOL { return shows(a,@"first-intact"); }));
    CHECK(a.session.pid == left);
    // The final shell ignores HUP. The app must stay alive long enough for
    // escalation and reaping even after its last window has disappeared.
    type(a, @"mkfifo hold && trap '' HUP && printf 'ignoring-%s\\n' hup && read wait <hold\r");
    CHECK(until(^BOOL { return shows(a,@"ignoring-hup") && !a.session.busy; }));
    [a performClose:nil];
    CHECK([controller applicationShouldTerminate:NSApp] == NSTerminateLater);
    CHECK(until(^BOOL { return ((TestApplication *)NSApp).replied; }));
    CHECK(kill(left,0) == -1 && errno == ESRCH);
    return true;
}

int main(int argc, const char **argv) {
    int helper = IchorPTYHelper(argc,argv);
    if (helper >= 0) return helper;
    @autoreleasepool {
        alarm(25);
        char dir[] = "/tmp/ichor-window.XXXXXXXX";
        if (!mkdtemp(dir)) return 1;
        NSString *home = [NSString stringWithUTF8String:dir];
        setenv("HOME", dir, 1);
        setenv("PATH","/usr/bin:/bin",1);
        setenv("HISTFILE","/dev/null",1);
        unsetenv("ENV");
        unsetenv("BASH_ENV");
        [TestApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        IchorApp *controller = [IchorApp new];
        [controller installMenu];
        [NSApp finishLaunching];
        bool ok = test(home,controller);
        for (NSWindow *w in NSApp.windows) if ([w isKindOfClass:IchorWindow.class]) [w close];
        [NSFileManager.defaultManager removeItemAtPath:home error:nil];
        if (!ok) return 1;
        puts("PASS: native tabs, directory, zoom, find, isolated input, cancel quit/close, shell exit and surviving peer");
        return 0;
    }
}
