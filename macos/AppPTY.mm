#import "AppPTY.h"
#include "InputQueue.hpp"

#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <util.h>

#include <climits>
#include <cstdlib>
#include <cstring>
#include <string>

namespace {
constexpr char helperFlag[] = "--ichor-internal-pty";

bool validSize(NSUInteger cols, NSUInteger rows) {
    return cols && cols <= USHRT_MAX && rows && rows <= USHRT_MAX;
}

bool absolutePath(NSString *path) {
    return [path hasPrefix:@"/"] && [path rangeOfString:@"\0"].location == NSNotFound;
}

int executable(const char *path) {
    struct stat info = {};
    if (!path || path[0] != '/') return EINVAL;
    if (stat(path, &info) != 0) return errno;
    if (!S_ISREG(info.st_mode)) return EACCES;
    return access(path, X_OK) == 0 ? 0 : errno;
}

// Finder or a test runner may leave some of 0, 1 and 2 vacant. Keep both
// ends out of that range so dup2 never has to inherit a close-on-exec target.
int protectDescriptor(int &fd) {
    if (fd >= 3) return fcntl(fd, F_SETFD, FD_CLOEXEC);
    int moved = fcntl(fd, F_DUPFD_CLOEXEC, 3);
    if (moved < 0) return -1;
    close(fd);
    fd = moved;
    return 0;
}

// Both exec boundaries use an explicit descriptor list. In particular, a
// library loaded by the helper before main cannot leak an fd into the shell.
class Spawn {
    posix_spawnattr_t attrs = nullptr;
    posix_spawn_file_actions_t actions = nullptr;
public:
    ~Spawn() {
        if (actions) posix_spawn_file_actions_destroy(&actions);
        if (attrs) posix_spawnattr_destroy(&attrs);
    }

    int run(pid_t *pid, const char *image, char **argv, char **env,
            int slave = -1, const char *directory = nullptr) {
        int error = posix_spawnattr_init(&attrs);
        if (!error) error = posix_spawn_file_actions_init(&actions);
        short flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF |
                      POSIX_SPAWN_SETSIGMASK | (pid ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETEXEC);
        sigset_t defaults, empty;
        sigfillset(&defaults);
        sigdelset(&defaults, SIGKILL);
        sigdelset(&defaults, SIGSTOP);
        sigemptyset(&empty);
        if (!error) error = posix_spawnattr_setflags(&attrs, flags);
        if (!error) error = posix_spawnattr_setsigdefault(&attrs, &defaults);
        if (!error) error = posix_spawnattr_setsigmask(&attrs, &empty);
        if (!error && directory) error = posix_spawn_file_actions_addchdir(&actions, directory);
        for (int fd = 0; !error && fd <= STDERR_FILENO; ++fd) {
            error = slave < 0 ? posix_spawn_file_actions_addinherit_np(&actions, fd)
                              : posix_spawn_file_actions_adddup2(&actions, slave, fd);
        }
        return error ? error : posix_spawn(pid, image, &actions, &attrs, argv, env);
    }
};

int launch(pid_t *pid, const char *shell, const char *directory, int slave) {
    char image[PATH_MAX];
    uint32_t length = sizeof(image);
    if (_NSGetExecutablePath(image, &length) != 0) return ENAMETOOLONG;
    // Resolve before the child changes directory. A test runner may be ./test.
    char resolved[PATH_MAX];
    if (!realpath(image, resolved)) return errno;

    const char *home = getenv("HOME");
    if (!home || home[0] != '/') home = NSHomeDirectory().fileSystemRepresentation;
    if (!home || home[0] != '/') return EINVAL;
    const char *name = NSUserName().UTF8String;
    if (!name) return EINVAL;
    std::string homeVar = std::string("HOME=") + home;
    std::string shellVar = std::string("ICHOR_PTY_SHELL=") + shell;
    std::string userVar = std::string("USER=") + name;
    char *env[] = {homeVar.data(), shellVar.data(), userVar.data(), nullptr};
    char *args[] = {resolved, const_cast<char *>(helperFlag), nullptr};
    return Spawn().run(pid, resolved, args, env, slave, directory);
}

int execShell(char *shell, const char *home, const char *user) {
    std::string homeVar = std::string("HOME=") + home;
    std::string shellVar = std::string("SHELL=") + shell;
    std::string userVar = std::string("USER=") + user;
    std::string loginVar = std::string("LOGNAME=") + user;
    // Finder has a minimal PATH. Never forward the host's environment, shell
    // startup overrides, dynamic loader settings, agent sockets or tokens.
    char path[] = "PATH=/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:"
                  "/usr/bin:/bin:/usr/sbin:/sbin";
    char lang[] = "LANG=en_US.UTF-8", term[] = "TERM=xterm-256color";
    char color[] = "COLORTERM=truecolor", program[] = "TERM_PROGRAM=ICHOR";
    char *env[] = {homeVar.data(), shellVar.data(), userVar.data(), loginVar.data(),
                   path, lang, term, color, program, nullptr};
    char interactive[] = "-i";
    char *args[] = {shell, interactive, nullptr};
    int error = Spawn().run(nullptr, shell, args, env);
    return error == ENOENT ? 127 : 126;
}

int waitForShell(pid_t pid) {
    int status;
    pid_t result;
    do { result = waitpid(pid, &status, 0); } while (result < 0 && errno == EINTR);
    if (result != pid) return 127;
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 127;
}

dispatch_group_t liveShells() {
    static dispatch_group_t group = dispatch_group_create();
    return group;
}

// One serial queue owns signalling and the exact waitpid, independent of UI
// lifetime and run-loop progress. Retire the pid before reaping so delayed
// escalation cannot target a recycled pid. Only delivery crosses back to main.
using StopShell = void (^)(pid_t foreground);
StopShell watchShell(pid_t pid, void (^finished)(int)) {
    dispatch_queue_t queue = dispatch_queue_create("ichor.pty.child", DISPATCH_QUEUE_SERIAL);
    __block dispatch_source_t source =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, queue);
    if (!source) {
        kill(pid, SIGKILL);
        dispatch_async(queue, ^{ waitForShell(pid); });
        return nil;
    }
    dispatch_group_enter(liveShells());
    __block bool live = true;
    // Keep the watcher alive until exit even if the tab has been released.
    dispatch_source_set_event_handler(source, ^{
        live = false;
        dispatch_source_cancel(source);
        source = nil;
        int status = waitForShell(pid);
        dispatch_group_leave(liveShells());
        dispatch_async(dispatch_get_main_queue(), ^{ finished(status); });
    });
    dispatch_resume(source);
    return ^(pid_t foreground) {
        dispatch_async(queue, ^{
            if (!live) return;
            if (foreground > 1 && foreground != pid && getsid(foreground) == pid)
                kill(-foreground, SIGHUP);
            kill(pid, SIGHUP);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), queue, ^{
                if (live) kill(pid, SIGKILL);
            });
        });
    };
}

// Each source has its own descriptor. A cancellation handler is the earliest
// safe point for close, even when the other source still has events queued.
dispatch_source_t ioSource(dispatch_source_type_t type, int fd, dispatch_block_t handler) {
    dispatch_source_t source = dispatch_source_create(type, fd, 0, dispatch_get_main_queue());
    if (source) {
        dispatch_source_set_event_handler(source, handler);
        dispatch_source_set_cancel_handler(source, ^{ close(fd); });
    }
    return source;
}

void stopSource(dispatch_source_t source, bool suspended, int fd) {
    if (source) {
        dispatch_source_cancel(source);
        if (suspended) dispatch_resume(source);
    } else if (fd >= 0) {
        close(fd);
    }
}
} // namespace

int IchorPTYHelper(int argc, const char **argv) {
    // No executable, command, directory or other parameter comes from argv.
    if (argc != 2 || !argv[1] || strcmp(argv[1], helperFlag) != 0) return -1;
    char *shell = getenv("ICHOR_PTY_SHELL");
    const char *home = getenv("HOME"), *user = getenv("USER");
    if (!shell || !home || home[0] != '/' || !user || !*user) return 126;
    if (getsid(0) != getpid() || executable(shell) != 0) return 126;
    // POSIX_SPAWN_SETSID created a fresh session. Duplicating a slave onto
    // stdio alone does not make it the controlling terminal on Darwin.
    if (ioctl(STDIN_FILENO, TIOCSCTTY, 0) < 0 || tcgetpgrp(STDIN_FILENO) != getpid()) return 126;
    return execShell(shell, home, user);
}

@implementation IchorPTY {
    int _master, _writeFD;
    pid_t _pid;
    dispatch_source_t _reader, _writer;
    StopShell _stopShell;
    ichor::InputQueue _input;
    BOOL _started, _writing, _closed, _exited;
    int _status;
}

- (instancetype)initWithShell:(NSString *)shell directory:(NSString *)path
                      columns:(NSUInteger)cols rows:(NSUInteger)rows error:(NSError **)error {
    if (!(self = [super init])) return nil;
    _master = _writeFD = -1;
    int failure = [self openShell:shell directory:path columns:cols rows:rows];
    if (failure) {
        [self close];
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:failure userInfo:nil];
        return nil;
    }
    return self;
}

- (int)openShell:(NSString *)shell directory:(NSString *)path
         columns:(NSUInteger)cols rows:(NSUInteger)rows {
    if (!validSize(cols, rows) || !absolutePath(shell) || !absolutePath(path)) return EINVAL;
    const char *program = shell.fileSystemRepresentation;
    const char *directory = path.fileSystemRepresentation;
    int error = executable(program);
    if (error || !directory) return error ? error : EINVAL;

    struct winsize size = {};
    size.ws_col = cols;
    size.ws_row = rows;
    int master, slave;
    if (openpty(&master, &slave, nullptr, nullptr, &size) < 0) return errno;
    _master = master;
    int flags = fcntl(_master, F_GETFL);
    if (flags < 0 || protectDescriptor(_master) < 0 || protectDescriptor(slave) < 0 ||
        fcntl(_master, F_SETFL, flags | O_NONBLOCK) < 0 ||
        (_writeFD = fcntl(_master, F_DUPFD_CLOEXEC, 3)) < 0) {
        error = errno;
    }
    if (!error) error = launch(&_pid, program, directory, slave);
    ::close(slave);
    if (error) return error;

    __weak IchorPTY *weakSelf = self;
    _stopShell = watchShell(_pid, ^(int status) { [weakSelf shellExited:status]; });
    if (!_stopShell) return ENOMEM;
    _reader = ioSource(DISPATCH_SOURCE_TYPE_READ, _master, ^{ [weakSelf drain]; });
    _writer = ioSource(DISPATCH_SOURCE_TYPE_WRITE, _writeFD, ^{ [weakSelf flushInput]; });
    return _reader && _writer ? 0 : ENOMEM;
}

+ (BOOL)notifyWhenReaped:(void (^)(void))completion {
    if (dispatch_group_wait(liveShells(), DISPATCH_TIME_NOW) == 0) return NO;
    dispatch_group_notify(liveShells(), dispatch_get_main_queue(), completion);
    return YES;
}

- (pid_t)pid { return _pid; }

- (BOOL)busy {
    if (_closed || _exited) return NO;
    if (_master < 0) return YES;
    pid_t foreground = tcgetpgrp(_master);
    return foreground <= 0 || foreground != _pid;
}

- (void)start {
    if (_closed || _started) return;
    _started = YES;
    dispatch_resume(_reader);
    if (_exited) [self drain];
}

- (BOOL)resizeColumns:(NSUInteger)cols rows:(NSUInteger)rows {
    if (_master < 0 || _exited || !validSize(cols, rows)) return NO;
    struct winsize size = {};
    size.ws_col = cols;
    size.ws_row = rows;
    return ioctl(_master, TIOCSWINSZ, &size) == 0;
}

- (BOOL)writeInput:(NSData *)data {
    if (_writeFD < 0 || _exited || !_input.append(data.bytes, data.length)) return NO;
    if (!_writing && _input.pending()) [self flushInput];
    return _writeFD >= 0;
}

- (void)flushInput {
    if (_writeFD < 0) return;
    if (!_input.flush(_writeFD)) {
        [self stopWriting];
        return;
    }
    if (_input.pending() && !_writing) {
        _writing = YES;
        dispatch_resume(_writer);
    } else if (!_input.pending() && _writing) {
        _writing = NO;
        dispatch_suspend(_writer);
    }
}

- (void)stopWriting {
    stopSource(_writer, !_writing, _writeFD);
    _writer = nil;
    _writeFD = -1;
    _writing = NO;
    _input = {};
}

- (void)stopIO {
    [self stopWriting];
    stopSource(_reader, !_started, _master);
    _reader = nil;
    _master = -1;
}

- (void)drain {
    if (_master < 0) return;
    uint8_t buffer[16384];
    const uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + NSEC_PER_MSEC;
    for (int burst = 0; burst < 8; ++burst) {
        ssize_t n = read(_master, buffer, sizeof buffer);
        if (n > 0) {
            void (^output)(NSData *) = _output;
            if (output) output([NSData dataWithBytes:buffer length:static_cast<NSUInteger>(n)]);
            if (_closed) return; // The receiver may close while handling a chunk.
            if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline) break;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) && !_exited) return;
        // EOF (including PTY EIO) and process exit can arrive in either order.
        // Once reaped, EAGAIN also ends the stream if a descendant kept a slave.
        [self stopIO];
        if (_exited) [self finish];
        return;
    }
    if (_exited) {
        __weak IchorPTY *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf drain]; });
    }
}

- (void)shellExited:(int)status {
    if (_closed) return;
    _stopShell = nil;
    _exited = YES;
    _status = status;
    [self stopWriting];
    if (!_started) return;
    if (_master >= 0) [self drain];
    else [self finish];
}

- (void)finish {
    void (^callback)(int) = _didExit;
    [self close];
    if (callback) callback(_status);
}

- (void)close {
    if (_closed) return;
    _closed = YES;
    if (_stopShell) {
        _stopShell(_master >= 0 ? tcgetpgrp(_master) : -1);
        _stopShell = nil;
    }
    [self stopIO];
    _output = nil;
    _didExit = nil;
}

- (void)dealloc { [self close]; }
@end
