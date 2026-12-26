// Independent disposable PTYs, one real echo path, no shells or user output.
// Default: foreground echo and background output use independent threads;
// the reader services a waiting echo between background reads, and every
// thread blocks instead of spinning. --baseline keeps the original combined
// producer/poll loop for before/after harness comparisons.
#include "ichor.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <util.h>
#else
#include <pty.h>
#endif

enum {
    MAX_SESSIONS = 100,
    COLS = 120,
    ROWS = 32,
    HISTORY = 1200,
    SAMPLES = 160,
    BURST_BYTES = 4096,
    PACED_BYTES = 640,
    BURST_NS = 8000000,
    KEY_SPACING_NS = 10000000,
    WARMUP_NS = 50000000
};

static struct pollfd readers[MAX_SESSIONS];
static int writers[MAX_SESSIONS], count;
static int legacy_harness, paced;
static uint64_t terminals[MAX_SESSIONS], received[MAX_SESSIONS];
static atomic_bool stop;
static uint8_t logs[150000];
static atomic_uint_fast64_t echo_ns[SAMPLES + 1];
static double total_ms[SAMPLES], pre_echo_ms[SAMPLES], post_echo_ms[SAMPLES];
static double echo_to_read_ms[SAMPLES], feed_ms[SAMPLES], snapshot_ms[SAMPLES];
static uint64_t revision;
static ichor_IchorView view;
static ichor_IchorCell cells[COLS * ROWS];
static uint8_t dirty[ROWS];
static uint64_t sent_at;
static int sample_count;
// Written only by the burst producer, read after pthread_join.
static uint64_t bursts, producer_waits, producer_start, offered_per_pty;
static uint64_t accepted[MAX_SESSIONS];

static void require(int ok, const char *what) {
    if (!ok) { fprintf(stderr, "load: %s failed (errno %d)\n", what, errno); exit(1); }
}

static uint64_t now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
}

static long peak_bytes(void) {
    struct rusage r;
    require(!getrusage(RUSAGE_SELF, &r), "getrusage");
#ifdef __APPLE__
    return r.ru_maxrss;
#else
    return r.ru_maxrss * 1024L;
#endif
}

static size_t make_logs(void) {
    size_t used = 0;
    for (int i = 0; i < HISTORY + ROWS; ++i) {
        int n = snprintf((char *)logs + used, sizeof logs - used,
                         "\033[32m%06d\033[0m compiling src/worker_%03d.rs  %055d\r\n", i, i % 137, i);
        require(n > 0 && (size_t)n < sizeof logs - used, "generate log");
        used += n;
    }
    return used;
}

static void emit_burst(size_t *offset, size_t stream, uint64_t *next) {
    uint64_t t = now();
    if (paced) {
        // Both schedules owe the same bytes per unit of wall time. Keep
        // debt as a counter, never a queue of output buffers.
        uint64_t ticks = 1 + (t - producer_start) / BURST_NS;
        offered_per_pty = ticks * PACED_BYTES;
        *next = producer_start + ticks * BURST_NS;
    } else {
        *next = t + BURST_NS;
    }
    ++bursts;
    for (int i = 1; i < count; ++i) {
        size_t size = stream - offset[i];
        if (size > BURST_BYTES) size = BURST_BYTES;
        if (paced && size > offered_per_pty - accepted[i]) size = offered_per_pty - accepted[i];
        if (!size) continue;
        ssize_t n = write(writers[i], logs + offset[i], size);
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        require(n > 0, "generate background output");
        accepted[i] += (uint64_t)n;
        offset[i] = (offset[i] + (size_t)n) % stream;
    }
}

static void publish_echo(uint64_t seq, uint64_t ts) {
    if (seq <= SAMPLES) atomic_store_explicit(&echo_ns[seq], ts, memory_order_release);
    // Make the timestamp visible before the echo enters the PTY.
    atomic_thread_fence(memory_order_seq_cst);
}

// Baseline harness: one producer thread polls the foreground slave with a
// 1 ms timeout, echoes the key and then emits every background burst. The
// original reader also polls with a 1 ms timeout.
static void *baseline_produce(void *arg) {
    (void)arg;
    struct pollfd key = {.fd = writers[0], .events = POLLIN};
    uint64_t next = now();
    size_t offset[MAX_SESSIONS] = {0};
    const size_t stream = strlen((const char *)logs);
    uint64_t seq = 0;
    while (!atomic_load(&stop)) {
        ++producer_waits;
        int ready = poll(&key, 1, 1);
        if (ready == -1 && errno == EINTR) continue;
        require(ready >= 0, "echo poll");
        if (ready > 0) {
            uint8_t c;
            require(read(key.fd, &c, 1) == 1, "receive key");
            publish_echo(seq++, now());
            require(write(key.fd, &c, 1) == 1, "echo key");
        }
        if (now() < next) continue;
        emit_burst(offset, stream, &next);
    }
    return NULL;
}

// Fixed harness: the foreground echo blocks on the slave and never waits
// behind a background burst.
static void *echo_produce(void *arg) {
    (void)arg;
    uint64_t seq = 0;
    for (;;) {
        uint8_t c;
        ssize_t n = read(writers[0], &c, 1);
        if (n < 0 && errno == EINTR) continue;
        require(n == 1, "receive key");
        publish_echo(seq++, now());
        ssize_t w;
        do { w = write(writers[0], &c, 1); } while (w < 0 && errno == EINTR);
        require(w == 1, "echo key");
        if (atomic_load_explicit(&stop, memory_order_relaxed)) break;
    }
    return NULL;
}

static void *background_produce(void *arg) {
    (void)arg;
    uint64_t next = now();
    size_t offset[MAX_SESSIONS] = {0};
    const size_t stream = strlen((const char *)logs);
    while (!atomic_load_explicit(&stop, memory_order_relaxed)) {
        uint64_t t = now();
        if (t < next) {
            // No foreground key can arrive here. Sleep to the next burst.
            struct timespec pause = {.tv_sec = 0, .tv_nsec = (long)(next - t)};
            ++producer_waits;
            if (nanosleep(&pause, NULL) == -1 && errno != EINTR) require(0, "background pause");
            continue;
        }
        emit_burst(offset, stream, &next);
    }
    return NULL;
}

// pre_echo ends when the echo producer has read the key and is about to write
// the echo into the PTY; post_echo covers echo write, master read, feed and
// incremental snapshot verification.
static int service_foreground(void) {
    uint8_t buf[16384];
    uint8_t key = (uint8_t)('A' + sample_count % 26);
    ssize_t n = read(readers[0].fd, buf, sizeof buf);
    require(n > 0, "PTY read");
    uint64_t t_read = now();
    uint64_t rev = ichor_feed(terminals[0], buf, (size_t)n);
    require(rev != 0, "parse");
    received[0] += (uint64_t)n;
    uint64_t t_feed = now();
    revision = ichor_snapshot(terminals[0], revision, &view, cells, COLS * ROWS, dirty, ROWS);
    uint64_t t_snap = now();
    uint64_t echoed = atomic_load_explicit(&echo_ns[sample_count], memory_order_acquire);
    require(sent_at && n == 1 && rev == revision && revision != 0 &&
            dirty[sample_count / COLS] && cells[sample_count].scalar == key,
            "echo in the correct cell");
    uint64_t t_end = now();
    require(echoed != 0 && echoed >= sent_at, "echo timestamp");
    total_ms[sample_count] = (double)(t_end - sent_at) / 1e6;
    pre_echo_ms[sample_count] = (double)(echoed - sent_at) / 1e6;
    post_echo_ms[sample_count] = (double)(t_end - echoed) / 1e6;
    echo_to_read_ms[sample_count] = (double)(t_read - echoed) / 1e6;
    feed_ms[sample_count] = (double)(t_feed - t_read) / 1e6;
    snapshot_ms[sample_count] = (double)(t_snap - t_feed) / 1e6;
    ++sample_count;
    sent_at = 0;
    return 0;
}

static int order(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static int rank_index(int n, int percent) {
    int index = (n * percent + 99) / 100 - 1;
    if (index < 0) index = 0;
    if (index >= n) index = n - 1;
    return index;
}

typedef struct { double p50, p95, p99, max; } Summary;

static Summary summarize(const double *values, int n) {
    double copy[SAMPLES];
    require(n > 0 && n <= SAMPLES, "summary size");
    memcpy(copy, values, (size_t)n * sizeof(double));
    qsort(copy, (size_t)n, sizeof(double), order);
    Summary s = {
        .p50 = copy[rank_index(n, 50)],
        .p95 = copy[rank_index(n, 95)],
        .p99 = copy[rank_index(n, 99)],
        .max = copy[rank_index(n, 100)]
    };
    return s;
}

static void measure(void) {
    const uint8_t reset[] = "\033[2J\033[H";
    require(ichor_feed(terminals[0], reset, sizeof reset - 1) != 0, "prepare probe");
    revision = ichor_snapshot(terminals[0], 0, &view, cells, COLS * ROWS, dirty, ROWS);
    require(revision && view.history_rows == HISTORY, "full history");
    for (int i = 0; i <= SAMPLES; ++i) atomic_store_explicit(&echo_ns[i], 0, memory_order_relaxed);
    sample_count = 0;
    sent_at = 0;
    atomic_store(&stop, false);

    producer_start = now();
    pthread_t echo_thread, background_thread;
    bool have_echo = false, have_background = false;
    if (legacy_harness) {
        require(!pthread_create(&background_thread, NULL, baseline_produce, NULL), "producer");
        have_background = true;
    } else {
        require(!pthread_create(&echo_thread, NULL, echo_produce, NULL), "echo producer");
        have_echo = true;
        if (count > 1) {
            require(!pthread_create(&background_thread, NULL, background_produce, NULL), "background producer");
            have_background = true;
        }
    }

    uint8_t buf[16384];
    uint64_t start = now();
    uint64_t next = start + WARMUP_NS;
    uint64_t deadline = start + 15000000000ULL;
    while (sample_count < SAMPLES) {
        uint64_t ts = now();
        require(ts - start < 15000000000ULL, "probe timeout");
        if (!sent_at && ts >= next) {
            uint8_t key = (uint8_t)('A' + sample_count % 26);
            sent_at = now();
            ssize_t w;
            do { w = write(readers[0].fd, &key, 1); } while (w < 0 && errno == EINTR);
            require(w == 1, "send key");
            next = sent_at + KEY_SPACING_NS;
        }
        int timeout = 1;
        if (!legacy_harness) {
            uint64_t wake = deadline;
            if (!sent_at && next < wake) wake = next;
            uint64_t t = now();
            if (wake <= t) timeout = 0;
            else {
                uint64_t remaining_ms = (wake - t + 999999ULL) / 1000000ULL;
                timeout = remaining_ms > INT_MAX ? INT_MAX : (int)remaining_ms;
            }
        }
        int ready = poll(readers, count, timeout);
        if (ready < 0 && errno == EINTR) continue;
        require(ready >= 0, "input poll");
        if (ready == 0) continue;
        if (readers[0].revents) {
            service_foreground();
            if (sample_count >= SAMPLES) break;
        }
        for (int i = 1; i < count; i++) {
            if (!readers[i].revents) continue;
            ssize_t n = read(readers[i].fd, buf, sizeof buf);
            require(n > 0, "PTY read");
            uint64_t rev = ichor_feed(terminals[i], buf, (size_t)n);
            require(rev != 0, "parse");
            received[i] += (uint64_t)n;
            if (!legacy_harness && sent_at) {
                struct pollfd foreground = {.fd = readers[0].fd, .events = POLLIN};
                int fr;
                do { fr = poll(&foreground, 1, 0); } while (fr < 0 && errno == EINTR);
                require(fr >= 0, "foreground poll");
                if (fr > 0 && (foreground.revents & POLLIN)) {
                    service_foreground();
                    if (sample_count >= SAMPLES) break;
                }
            }
        }
    }

    double seconds = (double)(now() - start) / 1e9;
    atomic_store(&stop, true);
    if (have_background) pthread_join(background_thread, NULL);
    if (have_echo) {
        uint8_t sentinel = '~';
        ssize_t w;
        do { w = write(readers[0].fd, &sentinel, 1); } while (w < 0 && errno == EINTR);
        require(w == 1, "stop echo");
        pthread_join(echo_thread, NULL);
    }

    uint64_t total = 0;
    for (int i = 1; i < count; i++) {
        require(received[i] > 0, "inactive PTY");
        total += received[i];
    }
    printf(",\"background_bursts\":%llu,\"producer_waits\":%llu",
           (unsigned long long)bursts, (unsigned long long)producer_waits);
    printf(",\"paced_bytes_per_second\":%llu", (unsigned long long)
           (paced ? (count - 1) * PACED_BYTES * (1000000000ULL / BURST_NS) : 0));
    Summary all = summarize(total_ms, SAMPLES);
    Summary pre = summarize(pre_echo_ms, SAMPLES);
    Summary post = summarize(post_echo_ms, SAMPLES);
    Summary leg = summarize(echo_to_read_ms, SAMPLES);
    Summary feed = summarize(feed_ms, SAMPLES);
    Summary snap = summarize(snapshot_ms, SAMPLES);
    printf(",\"mode\":\"%s\",\"samples\":%d,\"keys_verified\":%d,\"elapsed_s\":%.6f,"
           "\"background_bytes\":%llu,\"background_MB_s\":%.2f,"
           "\"p50_ms\":%.4f,\"p95_ms\":%.4f,\"p99_ms\":%.4f,\"max_ms\":%.4f,"
           "\"pre_echo_ms\":{\"p50\":%.4f,\"p95\":%.4f,\"p99\":%.4f,\"max\":%.4f},"
           "\"post_echo_ms\":{\"p50\":%.4f,\"p95\":%.4f,\"p99\":%.4f,\"max\":%.4f},"
           "\"stages_ms\":{"
           "\"echo_to_read\":{\"p50\":%.4f,\"p95\":%.4f,\"p99\":%.4f,\"max\":%.4f},"
           "\"feed\":{\"p50\":%.4f,\"p95\":%.4f,\"p99\":%.4f,\"max\":%.4f},"
           "\"snapshot\":{\"p50\":%.4f,\"p95\":%.4f,\"p99\":%.4f,\"max\":%.4f}}",
           legacy_harness ? "baseline" : "fixed", SAMPLES, sample_count, seconds,
           (unsigned long long)total, (double)total / seconds / 1e6,
           all.p50, all.p95, all.p99, all.max,
           pre.p50, pre.p95, pre.p99, pre.max,
           post.p50, post.p95, post.p99, post.max,
           leg.p50, leg.p95, leg.p99, leg.max,
           feed.p50, feed.p95, feed.p99, feed.max,
           snap.p50, snap.p95, snap.p99, snap.max);
}

static void usage(void) {
    fprintf(stderr, "Usage: load 1..100 [--memory|--baseline] [--paced]\n");
}

int main(int argc, char **argv) {
    if (argc < 2 || argc > 4) {
        usage();
        return 2;
    }
    count = atoi(argv[1]);
    require(count > 0 && count <= MAX_SESSIONS, "session count");
    int memory_only = 0;
    for (int i = 2; i < argc; ++i) {
        if (!strcmp(argv[i], "--memory")) memory_only = 1;
        else if (!strcmp(argv[i], "--baseline")) legacy_harness = 1;
        else if (!strcmp(argv[i], "--paced")) paced = 1;
        else { usage(); return 2; }
    }
    require(blood_thread_enter() == 0, "thread registration");
    size_t size = make_logs();
    struct winsize window = {.ws_col = COLS, .ws_row = ROWS};
    for (int i = 0; i < count; ++i) {
        require(openpty(&readers[i].fd, &writers[i], NULL, NULL, &window) == 0, "openpty");
        readers[i].events = POLLIN;
        struct termios mode;
        require(!tcgetattr(writers[i], &mode), "read tty mode");
        cfmakeraw(&mode);
        require(!tcsetattr(writers[i], TCSANOW, &mode), "raw mode");
        if (i > 0 || legacy_harness)
            require(fcntl(writers[i], F_SETFL, O_NONBLOCK) != -1, "nonblocking mode");
        terminals[i] = ichor_create(COLS, ROWS, HISTORY);
        require(terminals[i] && ichor_feed(terminals[i], logs, size), "initialize grid");
    }
    printf("{\"sessions\":%d,\"prefilled_peak_rss_bytes\":%ld", count, peak_bytes());
    if (!memory_only) measure();
    for (int i = 0; i < count; ++i) {
        close(writers[i]);
        close(readers[i].fd);
        require(ichor_destroy(terminals[i]), "release terminal");
    }
    blood_thread_leave();
    puts("}");
    return 0;
}
