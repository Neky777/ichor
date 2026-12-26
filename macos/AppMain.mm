#import "Standalone.h"
#import "AppPTY.h"

int main(int argc, const char **argv) {
    const int helper = IchorPTYHelper(argc, argv);
    if (helper >= 0) return helper;
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) IchorApp *app = [IchorApp new];
        NSApp.delegate = app;
        [app installMenu];
        [NSApp run];
    }
    return 0;
}
