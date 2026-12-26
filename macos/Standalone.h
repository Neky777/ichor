#pragma once

#import <AppKit/AppKit.h>

@class IchorPTY, IchorView;

// Each tab is a native window with one local PTY. No attachment to NEKYIA.
@interface IchorWindow : NSWindow <NSWindowDelegate>
@property (nonatomic, readonly) IchorPTY *session;
@property (nonatomic, readonly) IchorView *terminal;
@property (nonatomic, readonly) NSString *directory;
@property (nonatomic, readonly) CGFloat pointSize;
@property (nonatomic, copy) void (^onClose)(IchorWindow *);
- (instancetype)initWithShell:(NSString *)shell directory:(NSString *)folder
                    pointSize:(CGFloat)points frame:(NSRect)frame error:(NSError **)error;
- (void)showBeside:(IchorWindow *)anchor;
- (void)setTextSize:(CGFloat)points;
- (void)stop;
@end

@interface IchorApp : NSObject <NSApplicationDelegate>
- (void)installMenu;
- (void)showWindow:(IchorWindow *)window beside:(IchorWindow *)anchor;
- (void)newWindow:(id)sender;
- (void)newWindowForTab:(id)sender;
@end
