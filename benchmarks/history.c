// High-water RSS for short log lines after a complete history-ring wrap.
// Compile against each revision separately. No PTYs, renderer or model.
#include "ichor.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

int main(void) {
    enum { sessions = 12, cols = 160, rows = 32, history = 10000 };
    uint64_t handles[sessions];
    const char record[] = "build step passed\r\n";
    enum { stride = sizeof(record) - 1 };
    uint8_t block[100 * stride];
    for (int i = 0; i < 100; ++i) memcpy(block + i * stride, record, stride);
    const clock_t begin = clock();
    for (int i = 0; i < sessions; ++i) {
        uint64_t h = handles[i] = ichor_create(cols, rows, history);
        assert(h);
        for (int j = 0; j < 120; ++j) assert(ichor_feed(h, block, sizeof block));
        ichor_IchorView view;
        assert(ichor_active_view(h, &view) && view.history_rows == history);
        ichor_IchorCell line[cols];
        for (int j = 0; j <= history; j += history / 2) {
            assert(ichor_read_row(h, j, line, cols));
            for (int k = 0; k < cols; ++k)
                assert(line[k].scalar == (uint32_t)(k < stride - 2 ? record[k] : ' '));
        }
    }
    const double cpu = (clock() - begin) * 1000.0 / CLOCKS_PER_SEC;
    struct rusage usage;
    assert(!getrusage(RUSAGE_SELF, &usage));
#ifdef __APPLE__
    const double rss = usage.ru_maxrss / 1048576.0;
#else
    const double rss = usage.ru_maxrss / 1024.0;
#endif
    printf("%d grids %dx%d, %d history rows each, 12000 lines/grid: %.2f MiB peak RSS, %.2f ms CPU\n",
           sessions, cols, rows, history, rss, cpu);
    for (int i = 0; i < sessions; ++i) assert(ichor_destroy(handles[i]));
    return 0;
}
