#import "Standalone.h"
#import "AppPTY.h"
#import "IchorView.h"
#include <pwd.h>
#include <unistd.h>

static bool russian() {
    return [NSLocale.preferredLanguages.firstObject hasPrefix:@"ru"];
}
static NSString *L(NSString *en, NSString *ru) { return russian() ? ru : en; }

static NSString *loginShell(void) {
    const passwd *pw = getpwuid(getuid());
    const char *path = pw ? pw->pw_shell : nullptr;
    if (path && path[0] == '/' && access(path, X_OK) == 0) {
        NSString *result = [NSFileManager.defaultManager stringWithFileSystemRepresentation:path length:strlen(path)];
        if (result.length) return result;
    }
    return @"/bin/zsh";
}

static NSMenu *menu(NSMenu *parent, NSString *name) {
    NSMenu *child = [[NSMenu alloc] initWithTitle:name];
    NSMenuItem *item = [parent addItemWithTitle:name action:nil keyEquivalent:@""];
    item.submenu = child;
    return child;
}

static NSMenuItem *action(NSMenu *menu, id target, NSString *name, SEL selector, NSString *key) {
    NSMenuItem *item = [menu addItemWithTitle:name action:selector keyEquivalent:key];
    item.target = target;
    return item;
}

@implementation IchorApp {
    NSMutableSet<IchorWindow *> *_windows;
    CGFloat _size;
    BOOL _quitting, _replyPending;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _windows = [NSMutableSet set];
    _size = 14;
    return self;
}

- (IchorWindow *)front {
    NSWindow *main = NSApp.mainWindow;
    return [main isKindOfClass:IchorWindow.class] && [_windows containsObject:(id)main] ? (IchorWindow *)main : nil;
}

- (void)openFolder:(NSString *)folder beside:(IchorWindow *)anchor {
    if (_quitting) return;
    if (anchor && ![_windows containsObject:anchor]) anchor = nil;
    NSScreen *screen = anchor.screen ?: NSScreen.mainScreen;
    NSRect frame = NSMakeRect(0,0,MIN(984,screen.visibleFrame.size.width * 0.86),
                                  MIN(606,screen.visibleFrame.size.height * 0.78));
    if (anchor) frame.size = anchor.contentView.bounds.size;
    NSError *error = nil;
    IchorWindow *window = [[IchorWindow alloc] initWithShell:loginShell() directory:folder
                                                pointSize:anchor ? anchor.pointSize : _size
                                                    frame:frame error:&error];
    if (!window) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = L(@"Unable to open a terminal.", @"Не удалось открыть терминал.");
        alert.informativeText = error.localizedDescription ?: L(@"Check your login shell.", @"Проверьте оболочку входа.");
        [alert runModal];
        return;
    }
    [self showWindow:window beside:anchor];
}

- (void)showWindow:(IchorWindow *)window beside:(IchorWindow *)anchor {
    [_windows addObject:window];
    __weak IchorApp *weakApp = self;
    window.onClose = ^(IchorWindow *closed) {
        IchorApp *app = weakApp;
        if (app) [app->_windows removeObject:closed];
    };
    [window showBeside:anchor];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self newWindow:nil];
    [NSApp activate];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)hasWindows {
    if (!hasWindows && !_windows.count) [self newWindow:nil];
    return YES;
}

- (void)newWindow:(id)sender {
    [self openFolder:NSHomeDirectory() beside:nil];
}

- (void)newWindowForTab:(id)sender {
    IchorWindow *anchor = [_windows containsObject:sender] ? sender : self.front;
    [self openFolder:anchor.directory ?: NSHomeDirectory() beside:anchor];
}

- (void)chooseFolder:(id)sender {
    IchorWindow *anchor = self.front;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.allowsMultipleSelection = NO;
    panel.directoryURL = [NSURL fileURLWithPath:anchor.directory ?: NSHomeDirectory() isDirectory:YES];
    panel.prompt = L(@"Open Terminal", @"Открыть терминал");
    if ([panel runModal] == NSModalResponseOK && panel.URL.isFileURL)
        [self openFolder:panel.URL.path beside:anchor];
}

- (void)zoomText:(NSMenuItem *)sender {
    IchorWindow *front = self.front;
    if (!front) return;
    [front setTextSize:sender.tag ? front.pointSize + sender.tag : 14];
    _size = front.pointSize;
}

- (void)findText:(NSMenuItem *)sender {
    [self.front.terminal performFindAction:sender.tag russian:russian()];
}

- (void)followOutput:(id)sender { [self.front.terminal followOutput]; }

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(zoomText:)) {
        IchorWindow *w = self.front;
        return w && (item.tag == 0 || (item.tag > 0 ? w.pointSize < 28 : w.pointSize > 10));
    }
    if (item.action == @selector(findText:) || item.action == @selector(followOutput:)) return self.front != nil;
    return YES;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }

- (BOOL)confirmQuit {
    NSUInteger busy = 0;
    for (IchorWindow *window in _windows) {
        if (window.attachedSheet) { [window makeKeyAndOrderFront:nil]; return NO; }
        if (window.session.busy) ++busy;
    }
    if (!busy) return YES;
    NSAlert *alert = [NSAlert new];
    alert.messageText = L(@"Quit ICHOR?", @"Завершить ICHOR?");
    alert.informativeText = busy == 1 ?
        L(@"A command may still be running. Quitting closes all local terminals.",
          @"В одном из терминалов может выполняться команда. При выходе закроются все локальные терминалы.") :
        L(@"Commands may still be running in several terminals. Quitting closes all local terminals.",
          @"В нескольких терминалах могут выполняться команды. При выходе закроются все локальные терминалы.");
    [alert addButtonWithTitle:L(@"Cancel", @"Отмена")];
    [alert addButtonWithTitle:L(@"Quit", @"Завершить")];
    return [alert runModal] == NSAlertSecondButtonReturn;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (_quitting) return NSTerminateLater;
    if (![self confirmQuit]) return NSTerminateCancel;
    _quitting = YES;
    for (IchorWindow *window in _windows.allObjects) [window stop];
    // Keep servicing the main queue while a closing shell handles SIGHUP.
    // The last tab may already have been removed from the window set.
    dispatch_block_t reply = ^{
        if (!self->_replyPending) return;
        self->_replyPending = NO;
        [sender replyToApplicationShouldTerminate:YES];
    };
    if (![IchorPTY notifyWhenReaped:reply]) return NSTerminateNow;
    _replyPending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), reply);
    return NSTerminateLater;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    for (IchorWindow *window in _windows.allObjects) [window stop];
}

- (void)installMenu {
    NSMenu *bar = [NSMenu new];
    NSMenu *app = menu(bar, @"ICHOR");
    action(app,NSApp,L(@"About ICHOR",@"Об ICHOR"),@selector(orderFrontStandardAboutPanel:),@"");
    [app addItem:NSMenuItem.separatorItem];
    action(app,NSApp,L(@"Hide ICHOR",@"Скрыть ICHOR"),@selector(hide:),@"h");
    action(app,NSApp,L(@"Hide Others",@"Скрыть остальные"),@selector(hideOtherApplications:),@"h")
        .keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    action(app,NSApp,L(@"Show All",@"Показать все"),@selector(unhideAllApplications:),@"");
    [app addItem:NSMenuItem.separatorItem];
    action(app,NSApp,L(@"Quit ICHOR",@"Завершить ICHOR"),@selector(terminate:),@"q");

    NSMenu *file = menu(bar,L(@"File",@"Файл"));
    action(file,self,L(@"New Tab",@"Новая вкладка"),@selector(newWindowForTab:),@"t");
    action(file,self,L(@"New Window",@"Новое окно"),@selector(newWindow:),@"n");
    action(file,self,L(@"Open Folder…",@"Открыть папку…"),@selector(chooseFolder:),@"o");
    [file addItem:NSMenuItem.separatorItem];
    action(file,nil,L(@"Close",@"Закрыть"),@selector(performClose:),@"w");

    NSMenu *edit = menu(bar,L(@"Edit",@"Правка"));
    action(edit,nil,L(@"Copy",@"Скопировать"),@selector(copy:),@"c");
    action(edit,nil,L(@"Paste",@"Вставить"),@selector(paste:),@"v");
    action(edit,nil,L(@"Select All",@"Выбрать всё"),@selector(selectAll:),@"a");
    [edit addItem:NSMenuItem.separatorItem];
    action(edit,self,L(@"Find…",@"Найти…"),@selector(findText:),@"f").tag = NSTextFinderActionShowFindInterface;
    action(edit,self,L(@"Find Next",@"Найти далее"),@selector(findText:),@"g").tag = NSTextFinderActionNextMatch;
    NSMenuItem *previous = action(edit,self,L(@"Find Previous",@"Найти ранее"),@selector(findText:),@"g");
    previous.tag = NSTextFinderActionPreviousMatch;
    previous.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;

    NSMenu *view = menu(bar,L(@"View",@"Вид"));
    action(view,self,L(@"Larger Text",@"Увеличить шрифт"),@selector(zoomText:),@"=").tag = 1;
    NSMenuItem *plus = action(view,self,L(@"Larger Text",@"Увеличить шрифт"),@selector(zoomText:),@"+");
    plus.tag = 1;
    plus.hidden = plus.allowsKeyEquivalentWhenHidden = YES;
    action(view,self,L(@"Smaller Text",@"Уменьшить шрифт"),@selector(zoomText:),@"-").tag = -1;
    action(view,self,L(@"Actual Size",@"Исходный размер"),@selector(zoomText:),@"0");
    [view addItem:NSMenuItem.separatorItem];
    action(view,self,L(@"Follow Output",@"К концу вывода"),@selector(followOutput:),@"\uF701");
    action(view,nil,L(@"Enter Full Screen",@"На весь экран"),@selector(toggleFullScreen:),@"f")
        .keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagControl;

    NSMenu *windows = menu(bar,L(@"Window",@"Окно"));
    action(windows,nil,L(@"Minimize",@"Свернуть"),@selector(performMiniaturize:),@"m");
    action(windows,nil,L(@"Zoom",@"Изменить масштаб"),@selector(performZoom:),@"");
    [windows addItem:NSMenuItem.separatorItem];
    action(windows,nil,L(@"Show Previous Tab",@"Предыдущая вкладка"),@selector(selectPreviousTab:),@"[")
        .keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    action(windows,nil,L(@"Show Next Tab",@"Следующая вкладка"),@selector(selectNextTab:),@"]")
        .keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    action(windows,nil,L(@"Move Tab to New Window",@"Перенести вкладку в новое окно"),@selector(moveTabToNewWindow:),@"");
    action(windows,nil,L(@"Merge All Windows",@"Объединить все окна"),@selector(mergeAllWindows:),@"");
    NSApp.mainMenu = bar;
    NSApp.windowsMenu = windows;
}
@end
