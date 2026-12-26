// High-water RSS for log lines after a complete history-ring wrap.
// Compile against each revision separately. No PTYs, renderer or model.
#include "ichor.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

int main(int argc, char **argv) {
    enum { sessions = 12, max_cols = 160, rows = 32, history = 10000 };
    const char *mode = argc > 1 ? argv[1] : "short";
    const int resize = !strcmp(mode, "resize");
    const int narrow = !strcmp(mode, "narrow");
    const int medium = !strcmp(mode, "medium");
    if (argc > 2 || !(resize || narrow || medium || !strcmp(mode, "short"))) {
        fputs("usage: history [short|resize|medium|narrow]\n", stderr);
        return 2;
    }
    uint64_t handles[sessions];
    const int cols = narrow ? 48 : medium ? 120 : max_cols;
    char text[max_cols + 1] = "build step passed";
    if (narrow || medium) {
        const int n = narrow ? 24 : 80;
        memset(text, 'x', n);
        text[n] = 0;
    }
    char record[max_cols + 16];
    const int stride = snprintf(record, sizeof record, narrow || medium ? "\033[32m%s\033[0m\r\n" : "%s\r\n", text);
    assert(stride > 0 && stride < (int)sizeof record);
    uint8_t block[100 * sizeof record];
    for (int i = 0; i < 100; ++i) memcpy(block + i * stride, record, stride);
    clock_t begin = clock();
    for (int i = 0; i < sessions; ++i) {
        uint64_t h = handles[i] = ichor_create(cols, rows, history);
        assert(h);
        for (int j = 0; j < 120; ++j) assert(ichor_feed(h, block, 100 * stride));
    }
    if (resize) {
        begin = clock();
        for (int step = 0; step < 20; ++step) {
            const uint32_t height = step % 2 ? rows : rows - 1;
            for (int i = 0; i < sessions; ++i) {
                ichor_IchorView v;
                assert(ichor_resize(handles[i], cols, height));
                assert(ichor_active_view(handles[i], &v) && v.rows == height);
            }
        }
    }
    const double cpu = (clock() - begin) * 1000.0 / CLOCKS_PER_SEC;
    for (int i = 0; i < sessions; ++i) {
        const uint64_t h = handles[i];
        ichor_IchorView view;
        assert(ichor_active_view(h, &view) && view.history_rows == history);
        ichor_IchorCell line[max_cols];
        for (int j = 0; j <= history; j += history / 2) {
            assert(ichor_read_row(h, j, line, cols));
            for (int k = 0; k < cols; ++k)
                assert(line[k].scalar == (uint32_t)(k < (int)strlen(text) ? text[k] : ' '));
        }
    }
    struct rusage usage;
    assert(!getrusage(RUSAGE_SELF, &usage));
#ifdef __APPLE__
    const double rss = usage.ru_maxrss / 1048576.0;
#else
    const double rss = usage.ru_maxrss / 1024.0;
#endif
    printf("%s %d grids %dx%d, %d history rows each, 12000 lines/grid: %.2f MiB peak RSS, %.2f ms CPU\n",
           mode, sessions, cols, rows, history, rss, cpu);
    for (int i = 0; i < sessions; ++i) assert(ichor_destroy(handles[i]));
    return 0;
}
