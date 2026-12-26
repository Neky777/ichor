// Foundation-only release smoke test for the standalone app's local PTYs.
#import "AppPTY.h"
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <crt_externs.h>
#include <string>
#include <unistd.h>

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "app_pty:%d: %s failed\n", __LINE__, #expr); return false; \
} } while (0)

static void drain(double seconds) {
    @autoreleasepool {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
    }
}

struct Shell {
    IchorPTY *pty = nil;
    pid_t pid = -1;
    std::string bytes;
    int exits = 0, status = -1;
    bool closed = false, ordered = true;

    bool start(NSString *home) {
        NSError *error = nil;
        pty = [[IchorPTY alloc] initWithShell:@"/bin/sh" directory:home columns:80 rows:24 error:&error];
        if (!pty) {
            fprintf(stderr, "PTY init failed (%ld)\n", (long)error.code);
            return false;
        }
        pty.output = ^(NSData *data) {
            if (!NSThread.isMainThread || closed || exits) ordered = false;
            if (data.length) bytes.append(static_cast<const char *>(data.bytes), data.length);
        };
        pty.didExit = ^(int code) {
            if (!NSThread.isMainThread || closed || exits) ordered = false;
            ++exits;
            status = code;
        };
        [pty start];
        pid = pty.pid;
        return pid > 1 && send(@"printf '<pid:%s>' \"$$\"\n");
    }
    bool identified() const {
        return bytes.find("<pid:" + std::to_string(pid) + ">") != std::string::npos;
    }

    bool send(NSString *command) {
        return [pty writeInput:[command dataUsingEncoding:NSUTF8StringEncoding]];
    }
    bool saw(const char *marker) const { return bytes.find(marker) != std::string::npos; }
    bool reaped() const { return kill(pid, 0) == -1 && errno == ESRCH; }
    void close() {
        closed = true;
        [pty close];
        [pty close];
    }
    ~Shell() { if (!closed) close(); }
};

static bool exercise(NSString *home) {
    const auto deadline = Clock::now() + 6s;
    auto until = [&](auto ready) {
        while (!ready()) {
            if (Clock::now() >= deadline) return false;
            drain(0.02);
        }
        return true;
    };

    Shell a, b;
    CHECK(a.start(home) && b.start(home) && a.pid != b.pid);
    // Format markers inside the child so terminal echo cannot satisfy a check.
    CHECK(a.send(@"case $- in *i*) [ -t 0 ] && [ -t 1 ] && [ -t 2 ] && [ . -ef \"$HOME\" ] && "
                  "printf '<A:%s>' \"$(/bin/stty size </dev/tty)\";; esac\n"));
    CHECK(b.send(@"printf '<B:%s>' \"$(/bin/stty size </dev/tty)\"\n"));
    CHECK(until([&] { return a.saw("<A:24 80>") && b.saw("<B:24 80>") && !a.pty.busy && !b.pty.busy; }));

    CHECK(a.identified() && b.identified());
    CHECK([a.pty resizeColumns:113 rows:37]);
    CHECK(a.send(@"printf '<resized:%s>' \"$(/bin/stty size </dev/tty)\"\n"));
    CHECK(b.send(@"printf '<peer:%s>' \"$(/bin/stty size </dev/tty)\"\n"));
    CHECK(until([&] { return a.saw("<resized:37 113>") && b.saw("<peer:24 80>"); }));

    // Keep a separate foreground process group alive until we release it.
    CHECK(a.send(@"/bin/sh -c 'printf \"<job:%s>\" ready; read word; printf \"<job:%s>\" \"$word\"'\n"));
    CHECK(until([&] { return a.saw("<job:ready>") && a.pty.busy && !b.pty.busy; }));
    CHECK(a.send(@"done\n"));
    CHECK(until([&] { return a.saw("<job:done>") && !a.pty.busy; }));

    CHECK(a.send(@"printf '<end:%s>' A; exit 23\n"));
    CHECK(b.send(@"printf '<end:%s>' B; kill -KILL $$\n"));
    CHECK(until([&] { return a.exits && b.exits && a.reaped() && b.reaped(); }));
    CHECK(a.status == 23 && b.status == 128 + SIGKILL);
    CHECK(a.saw("<end:A>") && !a.saw("<end:B>") && !a.saw("<B:24 80>"));
    CHECK(b.saw("<end:B>") && !b.saw("<end:A>") && !b.saw("<A:24 80>") && !b.saw("<job:ready>"));

    Shell live;
    CHECK(live.start(home) && live.send(@"printf '<live:%s>' ready\n"));
    CHECK(until([&] { return live.saw("<live:ready>"); }));
    CHECK(live.identified());
    live.close();
    CHECK(until([&] { return live.reaped(); }));
    drain(0.05);
    CHECK(live.ordered && live.exits == 0);
    CHECK(a.ordered && b.ordered && a.exits == 1 && b.exits == 1);
    return true;
}

static bool isolatedTest() {
    std::string path = getenv("TMPDIR") ?: "/tmp";
    path += "/ichor-pty.XXXXXX";
    CHECK(mkdtemp(path.data()));
    NSString *home = [NSString stringWithUTF8String:path.c_str()];
    // Discard inherited startup hooks, credentials, and shell history settings.
    while (const char *entry = **_NSGetEnviron()) {
        std::string name(entry, strcspn(entry, "="));
        CHECK(unsetenv(name.c_str()) == 0);
    }
    CHECK(setenv("HOME", path.c_str(), 1) == 0 && setenv("TMPDIR", path.c_str(), 1) == 0);
    CHECK(setenv("PATH", "/usr/bin:/bin", 1) == 0 && setenv("LC_ALL", "C", 1) == 0);
    CHECK(setenv("TERM", "xterm-256color", 1) == 0 && setenv("HISTFILE", "/dev/null", 1) == 0);
    const bool passed = exercise(home);
    CHECK([NSFileManager.defaultManager removeItemAtPath:home error:nil]);
    return passed;
}

int main(int argc, const char **argv) {
    const int helper = IchorPTYHelper(argc, argv);
    if (helper >= 0) return helper;
    @autoreleasepool {
        alarm(10);
        if (!isolatedTest()) return 1;
        puts("PASS: app PTY isolation, size, foreground job, exit ordering and cleanup");
        return 0;
    }
}
