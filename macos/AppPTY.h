#pragma once

#import <Foundation/Foundation.h>
#include <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

// Call before starting the application or test runner. Return any nonnegative
// result from main. A normal invocation returns -1 without changing the process.
#ifdef __cplusplus
extern "C"
#endif
int IchorPTYHelper(int argc, const char * _Nonnull * _Nonnull argv);

// Local interactive terminal. All calls, callbacks and final release are on
// the main thread. Set both handlers before start and retain the session.
@interface IchorPTY : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
// Both paths must be absolute. Launch is immediate. The start method enables
// output and exit delivery, including an exit that happened before start.
- (nullable instancetype)initWithShell:(NSString *)shell
                             directory:(NSString *)path
                               columns:(NSUInteger)cols
                                  rows:(NSUInteger)rows
                                 error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;

@property(nonatomic, copy, nullable) void (^output)(NSData *bytes);
// Once after the last output on natural exit. Signals map to 128 + signal.
@property(nonatomic, copy, nullable) void (^didExit)(int status);
// Stable for this object's lifetime. The PTY exclusively owns child reaping.
@property(nonatomic, readonly) pid_t pid;
// YES for a foreground job or an unknown foreground group while running.
@property(nonatomic, readonly) BOOL busy;

// After closing the last window, keep AppKit alive until its shells have
// been reaped. Returns NO without scheduling a callback if none remain.
+ (BOOL)notifyWhenReaped:(void (^)(void))completion;
- (void)start;
// YES accepts the entire event for delivery, including any buffered suffix.
- (BOOL)writeInput:(NSData *)data;
- (BOOL)resizeColumns:(NSUInteger)cols rows:(NSUInteger)rows;
// Idempotent. Stops callbacks immediately and allows asynchronous reaping.
- (void)close;
@end

NS_ASSUME_NONNULL_END
