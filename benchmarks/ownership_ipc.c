// A reduced attach experiment, never used for a real session. Compare two
// independent OS processes with the same input. Both produce a desktop grid
// for each update. The transport is a local socket and never carries pointers.
#include "ichor.h"
#include <errno.h>
#include <inttypes.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { cols = 100, rows = 32, frames = 1500 };
typedef struct {
    ichor_IchorView view;
    ichor_IchorCell line[rows][cols];
} Screen;
typedef struct {
    ichor_IchorView view;
    uint8_t dirty[rows];
    uint8_t shift, begin[rows], end[rows];
    ichor_IchorCell changed[rows * cols];
} Patch;

static void check(int ok, const char *message) {
    if (!ok) {
        fprintf(stderr, "ownership-ipc: %s\n", message);
        exit(1);
    }
}
static void transfer(int fd, void *p, size_t n, int send) {
    uint8_t *bytes = p;
    while (n) {
        ssize_t m = send ? write(fd, bytes, n) : read(fd, bytes, n);
        if (m < 0 && errno == EINTR)
            continue;
        check(m > 0, "incomplete transfer");
        n -= (size_t)m;
        bytes += m;
    }
}
static uint64_t time_ns(void) {
    struct timespec t;
    check(clock_gettime(CLOCK_MONOTONIC, &t) == 0, "clock");
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}
static double cpu_ms(struct rusage usage) {
    return (usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000. +
           (usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000.;
}
static double rss_mib(struct rusage usage) {
#ifdef __APPLE__
    return usage.ru_maxrss / 1048576.;
#else
    return usage.ru_maxrss / 1024.;
#endif
}
static int compare(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}
static uint64_t start_parser(void) {
    check(blood_thread_enter() == 0, "Blood");
    uint64_t handle = ichor_create(cols, rows, 1024);
    check(handle != 0, "create");
    return handle;
}
static uint64_t snapshot(uint64_t handle, uint64_t rev, Screen *s, uint8_t *dirty) {
    uint64_t next = ichor_snapshot(handle, rev, &s->view, &s->line[0][0], cols * rows, dirty, rows);
    check(next && s->view.rows == rows && s->view.cols == cols, "snapshot");
    return next;
}
// A scroll hint only predicts a row move. Check every cell against the
// previous screen before eliding it. This also covers compound VT updates.
static void shift_rows(Screen *s, unsigned n) {
    check(n < rows, "shift");
    if (n)
        memmove(s->line, s->line + n, (rows - n) * sizeof s->line[0]);
}

static uint32_t encode(Patch *p, const Screen *s, Screen *prev, int spans) {
    size_t k = 0;
    p->view = s->view;
    if (spans)
        shift_rows(prev, p->shift);
    for (unsigned y = 0; y < rows; ++y) {
        unsigned lo = 0, hi = cols;
        if (spans) {
            if ((!p->shift && !p->dirty[y]) || !memcmp(prev->line[y], s->line[y], sizeof s->line[y])) {
                p->dirty[y] = 0;
                continue;
            }
            p->dirty[y] = 1;
            while (lo < cols && !memcmp(&prev->line[y][lo], &s->line[y][lo], sizeof *p->changed))
                ++lo;
            while (hi > lo && !memcmp(&prev->line[y][hi - 1], &s->line[y][hi - 1], sizeof *p->changed))
                --hi;
        }
        if (p->dirty[y]) {
            memcpy(p->changed + k, s->line[y] + lo, (hi - lo) * sizeof *p->changed);
            if (spans)
                memcpy(prev->line[y] + lo, s->line[y] + lo, (hi - lo) * sizeof *p->changed);
            p->begin[y] = lo;
            p->end[y] = hi;
            k += hi - lo;
        }
    }
    return (uint32_t)(offsetof(Patch, changed) + k * sizeof *p->changed);
}

// Desktop sends one acknowledgement per frame to measure full round trips.
// Send its final screen *after* measurement for exact comparison.
static void desktop(int fd, int single) {
    uint64_t handle = single ? 0 : start_parser(), rev = 0;
    Screen s = {0};
    Patch patch = {0};
    uint8_t ack = 1;
    transfer(fd, &ack, 1, 1);
    for (int i = 0; i < frames; ++i) {
        uint32_t size = 0;
        transfer(fd, &size, sizeof size, 0);
        check(size > 0 && size <= sizeof patch, "bad packet size");
        transfer(fd, &patch, size, 0);
        if (!single) {
            check(ichor_feed(handle, (const uint8_t *)&patch, size) != 0, "desktop feed");
            rev = snapshot(handle, rev, &s, patch.dirty);
        } else {
            check(size >= offsetof(Patch, changed), "short patch");
            s.view = patch.view;
            shift_rows(&s, patch.shift);
            size_t n = 0;
            for (unsigned y = 0; y < rows; ++y)
                if (patch.dirty[y]) {
                    unsigned lo = patch.begin[y], hi = patch.end[y];
                    check(lo < hi && hi <= cols, "span");
                    check(offsetof(Patch, changed) + (n + hi - lo) * sizeof *patch.changed <= size,
                          "short row");
                    memcpy(s.line[y] + lo, patch.changed + n, (hi - lo) * sizeof *patch.changed);
                    n += hi - lo;
                }
            check(offsetof(Patch, changed) + n * sizeof *patch.changed == size, "trailing bytes");
        }
        transfer(fd, &ack, 1, 1);
    }
    transfer(fd, &s, sizeof s, 1);
    if (handle) {
        check(ichor_destroy(handle) == 1, "destroy desktop");
        blood_thread_leave();
    }
    close(fd);
}

static void run(int single, int scroll) {
    int pair[2];
    check(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair), "socketpair");
    pid_t pid = fork();
    check(pid >= 0, "fork desktop");
    if (!pid) {
        close(pair[0]);
        desktop(pair[1], single);
        _exit(0);
    }
    close(pair[1]);
    int fd = pair[0];
    uint64_t handle = start_parser(), rev = 0, bytes = 0, times[frames];
    Screen s = {0}, result, prev = {0};
    uint64_t archived = 0;
    Patch patch = {0};
    uint8_t ack;
    transfer(fd, &ack, 1, 0);
    for (int i = 0; i < frames; ++i) {
        char raw[256];
        int n =
            snprintf(raw, sizeof raw, "%s\033[36mworker %04d\033[0m  Привет  task %04d  build pass ✓%s",
                     scroll ? "" : "\033[7;1H", i, i / 3, scroll ? "\r\n" : "\033[K");
        check(n > 0 && (size_t)n < sizeof raw, "fixture");
        uint64_t t = time_ns();
        check(ichor_feed(handle, (uint8_t *)raw, (size_t)n) != 0, "holder feed");
        void *payload = raw;
        uint32_t size = (uint32_t)n;
        if (single) {
            rev = snapshot(handle, rev, &s, patch.dirty);
            if (single == 2) {
                ichor_IchorStatus state;
                check(ichor_status(handle, &state) != 0, "status");
                uint64_t shift = state.archived - archived;
                patch.shift = shift < rows ? (uint8_t)shift : 0;
                archived = state.archived;
            }
            size = encode(&patch, &s, &prev, single == 2);
            payload = &patch;
        }
        transfer(fd, &size, sizeof size, 1);
        transfer(fd, payload, size, 1);
        transfer(fd, &ack, 1, 0);
        times[i] = time_ns() - t;
        bytes += size + sizeof size;
    }
    transfer(fd, &result, sizeof result, 0);
    close(fd);
    snapshot(handle, 0, &s, patch.dirty);
    check(!memcmp(&s, &result, sizeof s), "final grid or cursor mismatch");
    check(ichor_destroy(handle) == 1, "destroy holder");
    blood_thread_leave();
    int status;
    struct rusage a = {0}, b = {0};
    check(wait4(pid, &status, 0, &b) == pid && status == 0 && !getrusage(RUSAGE_SELF, &a), "usage");
    qsort(times, frames, sizeof *times, compare);
    printf("{\"stream\":\"%s\",\"path\":\"%s\",\"frames\":%d,\"bytes\":%" PRIu64
           ",\"cpu_ms\":%.2f,\"peak_mib\":[%.2f,%.2f],\"p50_us\":%.2f,\"p95_us\":%.2f}\n",
           scroll ? "scroll" : "edit",
           single == 2 ? "spans"
           : single    ? "rows"
                       : "raw",
           frames, bytes, cpu_ms(a) + cpu_ms(b), rss_mib(a), rss_mib(b), times[frames / 2] / 1000.,
           times[frames * 95 / 100] / 1000.);
    fflush(stdout);
}

int main(void) {
    for (int i = 0; i < 6; ++i) {
        // Fresh processes per path so peak RSS is not carried between trials.
        pid_t pid = fork();
        check(pid >= 0, "fork holder");
        if (!pid) {
            run(i % 3, i / 3);
            _exit(0);
        }
        int status;
        check(waitpid(pid, &status, 0) == pid && status == 0, "holder failed");
    }
    return 0;
}
