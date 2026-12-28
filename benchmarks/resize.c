// Time only resize calls. Dump both screens outside the timer for comparison.
#include "ichor.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static uint64_t now(void) {
    struct timespec ts;
    assert(clock_gettime(CLOCK_MONOTONIC, &ts) == 0);
    return (uint64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
}

static void send_text(uint64_t h, const char *s) {
    assert(ichor_feed(h, (const uint8_t *)s, strlen(s)));
}

static void snapshot(uint64_t h, int primary, uint32_t alternate, uint32_t cols, uint32_t rows) {
    ichor_IchorView v = {0};
    ichor_IchorCell row[120] = {0};
    assert(primary ? ichor_primary_view(h, &v) : ichor_active_view(h, &v));
    assert(v.alternate == alternate && v.cols == cols && v.rows == rows);
    assert(fwrite(&v, sizeof(v), 1, stdout) == 1);
    for (unsigned y = 0; y < v.history_rows + rows; ++y) {
        assert(primary ? ichor_read_primary_row(h, y, row, cols) : ichor_read_row(h, y, row, cols));
        assert(fwrite(row, sizeof(*row), cols, stdout) == cols);
    }
}

int main(int argc, char **argv) {
    if (argc != 2 || (strcmp(argv[1], "height") && strcmp(argv[1], "width"))) return 2;
    int same = !strcmp(argv[1], "height");
    uint64_t h = ichor_create(120, 32, 1200);
    assert(h);
    for (int i = 0; i < 1350; ++i) {
        char line[256];
        snprintf(line, sizeof(line), "%06d \033[32mTask completed · Готово 京都 ■\033[0m   "
                 "0123456789 abcdefghijklmnopqrstuvwxyz 0123456789\r\n", i);
        send_text(h, line);
    }
    send_text(h, "prompt> \033[?1049hfull screen app\r\n\033[34mSession ✓\033[0m");
    unsigned long long elapsed = 0;
    for (int i = 0; i < (same ? 200 : 12); ++i) {
        int w = (same || (i & 1)) ? 120 : 72;
        int r = (i & 1) ? 32 : 24;
        uint64_t start = now();
        assert(ichor_resize(h, w, r));
        elapsed += now() - start;
        if (i < 2) {
            snapshot(h, 0, 1, w, r);
            snapshot(h, 1, 0, w, r);
        }
    }
    snapshot(h, 0, 1, 120, 32);
    snapshot(h, 1, 0, 120, 32);
    send_text(h, "\033[?1049l");
    snapshot(h, 0, 0, 120, 32);
    assert(ichor_finish(h) && ichor_destroy(h));
    fprintf(stderr, "%llu\n", elapsed);
    return 0;
}
