#include "ichor.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

// An eager cell array is the oracle for the grid's lazy suffix. Feed edits
// repeatedly so a recycled slot cannot hide stale text or paint for one turn.
typedef ichor_IchorCell Cell;
enum { MAXIMUM = 240 };

static unsigned seed = 987;
static unsigned choose(unsigned limit) {
    seed = seed * 1664525u + 1013904223u;
    return (seed >> 8) % limit;
}

static void feed(uint64_t t, const char *s) {
    assert(ichor_feed(t, (const uint8_t *)s, strlen(s)));
}

static void split(Cell *line, unsigned width, unsigned x) {
    if (x && x < width && !line[x].scalar)
        line[x - 1] = line[x] = (Cell){.scalar = 32};
}

static void exercise(unsigned width) {
    Cell line[MAXIMUM], actual[MAXIMUM];
    uint64_t t = ichor_create(width, 1, 0);
    assert(t);
    for (unsigned frame = 0; frame < 240; ++frame) {
        feed(t, frame % 2 ? "\r\033[0;45m\033[2K" : "\r\033[0m\033[2K");
        unsigned left = frame % 3 ? choose(width + 1) : width;
        while (left) {
            if (!choose(5)) feed(t, "\033[38;2;20;40;60;42m");
            unsigned glyph = choose(4);
            if (glyph == 0 && left >= 2) {
                feed(t, "京");
                left -= 2;
            } else {
                feed(t, glyph == 1 ? "e\xcc\x81" : "Q");
                --left;
            }
        }
        assert(ichor_read_row(t, 0, line, width));
        for (unsigned step = 0; step < 32; ++step) {
            const unsigned x = choose(width);
            unsigned count = choose(width + 3) + 1;
            const unsigned insert = choose(2), bg = choose(3);
            char op[80];
            snprintf(op, sizeof op, "\033[%uG\033[0;%um\033[%u%c", x + 1,
                     bg ? 40 + bg : 49, count, insert ? '@' : 'P');
            feed(t, op);
            if (count > width - x) count = width - x;
            split(line, width, x);
            split(line, width, insert ? width - count : x + count);
            size_t bytes = (width - x - count) * sizeof(Cell);
            if (insert) memmove(line + x + count, line + x, bytes);
            else memmove(line + x, line + x + count, bytes);
            const unsigned from = insert ? x : width - count;
            for (unsigned i = from; i < from + count; ++i)
                line[i] = (Cell){.scalar = 32, .bg = bg ? 0x01000000u | bg : 0};
            assert(ichor_read_row(t, 0, actual, width));
            for (unsigned i = 0; i < width; ++i) {
                if (!memcmp(&actual[i], &line[i], sizeof(Cell))) continue;
                fprintf(stderr, "width=%u frame=%u step=%u col=%u seed=%u\n",
                        width, frame, step, i, seed);
                assert(0);
            }
        }
    }
    assert(ichor_destroy(t));
}

int main(void) {
    const unsigned widths[] = {1, 2, 3, 6, 9, 14, 31, 80, 120, MAXIMUM};
    for (unsigned i = 0; i < sizeof widths / sizeof *widths; ++i) exercise(widths[i]);
    puts("PASS: 76,800 row edits matched the eager cell model");
}
