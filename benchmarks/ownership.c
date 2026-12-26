// Replay the same ANSI chunks in one process with a real holder and
// renderer grid. Only the second parser varies. See docs/ownership.md.
#include "ichor.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { cols = 120, rows = 32, history = 1200, chunks = 192, rounds = 9 };
enum Work { sparse, cursor, scroll };
static const char *names[] = {"sparse", "cursor", "scroll"};

typedef struct {
    uint8_t bytes[2304];
    size_t len;
} Input;
typedef struct {
    ichor_IchorView view;
    ichor_IchorCell cells[cols * rows];
} Grid;
static Input input[chunks];
static Grid reference[chunks];
static uint8_t masks[chunks][rows];

static void check(int ok) {
    if (!ok) {
        fputs("ownership: invalid fixture or inconsistent grids\n", stderr);
        exit(1);
    }
}

static void fixture(enum Work work) {
    for (int i = 0; i < chunks; ++i) {
        Input *p = &input[i];
        p->len = 0;
        for (int j = 0; p->len < 2048; ++j) {
            char *s = (char *)p->bytes + p->len;
            size_t n = sizeof p->bytes - p->len;
            int written;
            if (work == cursor)
                written = snprintf(s, n, "\033[%d;%dH", 1 + (i * 5 + j * 3) % rows,
                                   1 + (i * 13 + j * 7) % cols);
            else if (work == sparse)
                written = snprintf(
                    s, n, "\033[32;1H\033[2K\033[36mstatus\033[0m chunk=%03d step=%03d | Сборка 京都 ✓",
                    i, j);
            else
                written =
                    snprintf(s, n, "\033[3%dmworker\033[0m %04d  Привет 京都  step %04d passed ✓\r\n",
                             i % 7, i, j);
            check(written > 0 && (size_t)written < n);
            p->len += written;
        }
    }
}

static uint64_t parser(void) {
    uint64_t h = ichor_create(cols, rows, history);
    check(h != 0);
    for (int i = 0; i < 1300; ++i) {
        uint8_t line[] = "prefill: 0123456789  ICHOR  Привет 京都\r\n";
        check(ichor_feed(h, line, sizeof line - 1) != 0);
    }
    return h;
}
static uint64_t snapshot(uint64_t h, uint64_t rev, Grid *g, uint8_t *mask) {
    uint64_t r = ichor_snapshot(h, rev, &g->view, g->cells, cols * rows, mask, rows);
    check(r != 0);
    return r;
}
static double cpu(void) {
    struct timespec t;
    check(!clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t));
    return t.tv_sec * 1000. + t.tv_nsec / 1e6;
}

// The reference is a full, independent snapshot for every chunk. Verification
// occurs only in the untimed pass. Timed passes always check the final state.
static double batch(int two, int verify) {
    Grid holder, renderer;
    uint8_t dirty[rows], other[rows];
    uint64_t a = parser(), b = two ? parser() : 0;
    uint64_t ra = snapshot(a, 0, &holder, dirty), rb = 0;
    if (two)
        rb = snapshot(b, 0, &renderer, other);
    else
        renderer = holder;
    double before = cpu();
    for (int i = 0; i < chunks; ++i) {
        Input *p = &input[i];
        check(ichor_feed(a, p->bytes, p->len) != 0);
        ra = snapshot(a, ra, &holder, dirty);
        if (two) {
            check(ichor_feed(b, p->bytes, p->len) != 0);
            rb = snapshot(b, rb, &renderer, other);
            if (verify)
                check(!memcmp(dirty, other, rows));
        } else {
            renderer.view = holder.view;
            for (int y = 0; y < rows; ++y)
                if (dirty[y])
                    memcpy(renderer.cells + y * cols, holder.cells + y * cols,
                           cols * sizeof *holder.cells);
        }
        if (verify) {
            if (two) {
                snapshot(a, 0, &reference[i], other);
                memcpy(masks[i], dirty, rows);
            }
            check(!memcmp(masks[i], dirty, rows) && !memcmp(&holder, &reference[i], sizeof holder) &&
                  !memcmp(&renderer, &reference[i], sizeof renderer));
        }
    }
    double elapsed = cpu() - before;
    check(!memcmp(&renderer, &holder, sizeof holder));
    check(ichor_destroy(a) && (!two || ichor_destroy(b)));
    return elapsed;
}

static double peak_mib(int two) {
    pid_t pid = fork();
    check(pid >= 0);
    if (!pid) {
        check(!blood_thread_enter());
        batch(two, 0);
        blood_thread_leave();
        _exit(0);
    }
    struct rusage usage = {0};
    int status;
    check(wait4(pid, &status, 0, &usage) == pid && !status);
#ifdef __APPLE__
    return usage.ru_maxrss / 1048576.;
#else
    return usage.ru_maxrss / 1024.;
#endif
}
static int compare(const void *p, const void *q) {
    const double a = *(const double *)p, b = *(const double *)q;
    return (a > b) - (a < b);
}

int main(void) {
    fixture(scroll);
    double one = peak_mib(0), two = peak_mib(1);
    printf("{\"stream\":\"scroll\",\"peak_mib_one\":%.2f,\"peak_mib_two\":%.2f}\n", one, two);
    check(!blood_thread_enter());
    for (int k = sparse; k <= scroll; ++k) {
        fixture((enum Work)k);
        batch(1, 1);
        batch(0, 1);
        int changed = 0;
        for (int i = 0; i < chunks; ++i)
            for (int y = 0; y < rows; ++y)
                changed += masks[i][y];
        check(changed == (k == cursor ? 0 : k == sparse ? chunks : chunks * rows));
        double ms[2][rounds];
        for (int i = 0; i < rounds; ++i) {
            ms[i % 2][i] = batch(i % 2, 0);
            ms[1 - i % 2][i] = batch(1 - i % 2, 0);
        }
        for (int mode = 0; mode < 2; ++mode)
            qsort(ms[mode], rounds, sizeof(double), compare);
        printf("{\"stream\":\"%s\",\"dirty_rows\":%d,\"cpu_ms_one\":%.3f,\"cpu_ms_two\":%.3f}\n",
               names[k], changed, ms[0][rounds / 2], ms[1][rounds / 2]);
    }
    blood_thread_leave();
    return 0;
}
