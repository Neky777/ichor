// Feed-only benchmark for the libghostty-vt 1.1 C API.
#include <ghostty/vt.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

enum { COLS = 120, ROWS = 32, HISTORY = 1200, CHUNK = 16384, PAGE_ROWS = 396 };

static void check(GhosttyResult result) {
    if (result != GHOSTTY_SUCCESS) {
        fprintf(stderr, "libghostty-vt error %d\n", (int)result);
        exit(EXIT_FAILURE);
    }
}

static uint8_t *preload(size_t *len) {
    size_t capacity = CHUNK;
    uint8_t *bytes = malloc(capacity);
    if (!bytes) exit(EXIT_FAILURE);
    *len = 0;
    for (;;) {
        if (*len == capacity) {
            if (capacity > SIZE_MAX / 2) exit(EXIT_FAILURE);
            capacity *= 2;
            uint8_t *next = realloc(bytes, capacity);
            if (!next) exit(EXIT_FAILURE);
            bytes = next;
        }
        size_t n = fread(bytes + *len, 1, capacity - *len, stdin);
        *len += n;
        if (ferror(stdin)) {
            perror("stdin");
            exit(EXIT_FAILURE);
        }
        if (feof(stdin)) return bytes;
    }
}

static void json_string(const uint8_t *text, size_t len) {
    putchar('"');
    for (size_t i = 0; i < len; ++i) {
        uint8_t c = text[i];
        if (c < 0x20) {
            printf("\\u%04x", (unsigned)c);
        } else {
            if (c == '"' || c == '\\') putchar('\\');
            putchar(c);
        }
    }
    putchar('"');
}

static void frame(GhosttyTerminal term, size_t revision) {
    uint16_t cols, rows, x, y;
    bool visible;
    GhosttyTerminalScreen screen;
    size_t retained;
    check(ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_COLS, &cols));
    check(ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_ROWS, &rows));
    check(ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x));
    check(ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y));
    check(ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_CURSOR_VISIBLE, &visible));
    check(ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen));
    check(ghostty_terminal_get(term, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &retained));

    // The benchmark exposes only the newest HISTORY rows of the page-backed grid.
    printf("{\"version\":1,\"base\":0,\"revision\":%zu,\"cols\":%u,\"rows\":%u,"
           "\"cursor_x\":%u,\"cursor_y\":%u,\"cursor_visible\":%s,\"alternate\":%s,"
           "\"history_rows\":%zu,\"ghostty_scrollback_rows\":%zu,\"lines\":[",
           revision, cols, rows, x, y, visible ? "true" : "false",
           screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE ? "true" : "false",
           retained < HISTORY ? retained : HISTORY, retained);

    // Format physical rows separately so even empty bottom rows survive trimming.
    GhosttyFormatter fmt;
    check(ghostty_formatter_terminal_new(NULL, &fmt, term));
    for (uint16_t row = 0; row < rows; ++row) {
        GhosttySelection span = {0};
        GhosttyPoint point = {.tag = GHOSTTY_POINT_TAG_ACTIVE};
        point.value.coordinate.y = row;
        check(ghostty_terminal_grid_ref(term, point, &span.start));
        point.value.coordinate.x = cols - 1;
        check(ghostty_terminal_grid_ref(term, point, &span.end));
        check(ghostty_formatter_set(fmt, GHOSTTY_FORMATTER_OPT_SELECTION, &span));
        uint8_t *text;
        size_t len;
        check(ghostty_formatter_format_alloc(fmt, NULL, &text, &len));
        printf("%s{\"y\":%u,\"text\":", row ? "," : "", row);
        json_string(text, len);
        putchar('}');
        ghostty_free(NULL, text, len);
    }
    ghostty_formatter_free(fmt);
    puts("]}");
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--version") == 0) {
        GhosttyOptimizeMode mode;
        bool simd;
        check(ghostty_build_info(GHOSTTY_BUILD_INFO_OPTIMIZE, &mode));
        check(ghostty_build_info(GHOSTTY_BUILD_INFO_SIMD, &simd));
        printf("libghostty-vt %s ReleaseFast=%d SIMD=%d\n", ghostty_version(),
               mode == GHOSTTY_OPTIMIZE_RELEASE_FAST, simd);
        return 0;
    }
    // bench.py passes --memory for --reference and no flags for --baseline.
    bool memory = argc == 2 && strcmp(argv[1], "--memory") == 0;
    if ((argc != 1 && !memory) || isatty(STDIN_FILENO)) {
        fprintf(stderr, "usage: %s [--memory] < stream\n", argv[0]);
        return EXIT_FAILURE;
    }

    size_t len;
    uint8_t *bytes = preload(&len);
    GhosttyTerminal term;
    check(ghostty_terminal_new(NULL, &term, COLS, ROWS));
    // Ghostty prunes a whole page on overflow. Reserve enough for the oldest
    // partial page and disable the independent, much smaller default byte cap.
    size_t lines = HISTORY + PAGE_ROWS - 1;
    size_t unlimited = SIZE_MAX;
    check(ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &unlimited));
    check(ghostty_terminal_set(term, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines));

    size_t revision = 1;
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    for (size_t pos = 0; pos < len; pos += CHUNK) {
        size_t remaining = len - pos;
        ghostty_terminal_vt_write(term, bytes + pos, remaining < CHUNK ? remaining : CHUNK);
        ++revision;
    }
    uint64_t elapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start;

    free(bytes);
    frame(term, revision);
    ghostty_terminal_free(term);
    if (fflush(stdout) || ferror(stdout)) return EXIT_FAILURE;
    fprintf(stderr, "%" PRIu64, elapsed);
    return 0;
}
