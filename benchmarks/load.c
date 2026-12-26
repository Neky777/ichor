// Independent disposable PTYs, one real echo path, no shells or user output.
#include "ichor.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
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

enum { MAX_SESSIONS = 100, COLS = 120, ROWS = 32, HISTORY = 1200, SAMPLES = 160 };
static struct pollfd readers[MAX_SESSIONS];
static int writers[MAX_SESSIONS], count;
static uint64_t terminals[MAX_SESSIONS], received[MAX_SESSIONS];
static atomic_bool stop;
static uint8_t logs[150000];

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

// Foreground reads from the slave and echoes the actual key. The same
// producer sends a paced 4 KiB burst to each background slave every 8 ms.
static void *produce(void *arg) {
    (void)arg;
    struct pollfd key = {.fd = writers[0], .events = POLLIN};
    uint64_t next = now();
    size_t offset[MAX_SESSIONS] = {0};
    const size_t stream = strlen((const char *)logs);
    while (!atomic_load(&stop)) {
        int ready = poll(&key, 1, 1);
        if (ready == -1 && errno == EINTR) continue;
        require(ready >= 0, "echo poll");
        if (ready > 0) {
            uint8_t c;
            require(read(key.fd, &c, 1) == 1, "receive key");
            require(write(key.fd, &c, 1) == 1, "echo key");
        }
        if (now() < next) continue;
        next = now() + 8000000;
        for (int i = 1; i < count; ++i) {
            size_t size = stream - offset[i];
            if (size > 4096) size = 4096;
            ssize_t n = write(writers[i], logs + offset[i], size);
            if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
            require(n > 0, "generate background output");
            offset[i] = (offset[i] + (size_t)n) % stream;
        }
    }
    return NULL;
}

static int order(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static void measure(void) {
    ichor_IchorCell cells[COLS * ROWS];
    ichor_IchorView view;
    uint8_t dirty[ROWS], buf[16384];
    const uint8_t reset[] = "\033[2J\033[H";
    require(ichor_feed(terminals[0], reset, sizeof reset - 1) != 0, "prepare probe");
    uint64_t revision = ichor_snapshot(terminals[0], 0, &view, cells, COLS * ROWS, dirty, ROWS);
    require(revision && view.history_rows == HISTORY, "full history");
    pthread_t peer;
    require(!pthread_create(&peer, NULL, produce, NULL), "producer");
    double ms[SAMPLES];
    uint64_t start = now(), next = start + 50000000, sent = 0;
    int sample = 0;
    while (sample < SAMPLES) {
        uint64_t ts = now();
        require(ts - start < 15000000000ULL, "probe timeout");
        uint8_t key = 'A' + sample % 26;
        if (!sent && ts >= next) {
            sent = now();
            require(write(readers[0].fd, &key, 1) == 1, "send key");
            next = sent + 10000000;
        }
        int ready = poll(readers, count, 1);
        if (ready < 0 && errno == EINTR) continue;
        require(ready >= 0, "input poll");
        for (int i = 0; i < count; i++) {
            if (!readers[i].revents) continue;
            ssize_t n = read(readers[i].fd, buf, sizeof buf);
            require(n > 0, "PTY read");
            uint64_t rev = ichor_feed(terminals[i], buf, n);
            require(rev != 0, "parse");
            received[i] += n;
            if (i) continue;
            revision = ichor_snapshot(terminals[0], revision, &view, cells, COLS * ROWS, dirty, ROWS);
            require(sent && n == 1 && rev == revision && dirty[sample / COLS] &&
                    cells[sample].scalar == key, "echo in the correct cell");
            ms[sample++] = (now() - sent) / 1e6;
            sent = 0;
        }
    }
    double seconds = (now() - start) / 1e9;
    atomic_store(&stop, true);
    pthread_join(peer, NULL);
    uint64_t total = 0;
    for (int i = 1; i < count; i++) {
        require(received[i] > 0, "inactive PTY");
        total += received[i];
    }
    qsort(ms, SAMPLES, sizeof(double), order);
    printf(",\"samples\":%d,\"background_MB_s\":%.2f,\"p50_ms\":%.4f,\"p95_ms\":%.4f,"
           "\"p99_ms\":%.4f,\"max_ms\":%.4f", SAMPLES, total / seconds / 1e6,
           ms[79], ms[151], ms[158], ms[159]);
}

int main(int argc, char **argv) {
    if (argc < 2 || argc > 3 || (argc == 3 && strcmp(argv[2], "--memory"))) {
        fprintf(stderr, "Usage: load 1..100 [--memory]\n");
        return 2;
    }
    count = atoi(argv[1]);
    require(count > 0 && count <= MAX_SESSIONS, "session count");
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
        require(fcntl(writers[i], F_SETFL, O_NONBLOCK) != -1, "nonblocking mode");
        terminals[i] = ichor_create(COLS, ROWS, HISTORY);
        require(terminals[i] && ichor_feed(terminals[i], logs, size), "initialize grid");
    }
    printf("{\"sessions\":%d,\"prefilled_peak_rss_bytes\":%ld", count, peak_bytes());
    if (argc == 2) measure();
    for (int i = 0; i < count; ++i) {
        close(writers[i]);
        close(readers[i].fd);
        require(ichor_destroy(terminals[i]), "release terminal");
    }
    blood_thread_leave();
    puts("}");
}
