#include "ichor.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

enum { COLS = 40, ROWS = 5, HISTORY = 9, SIZE = COLS * ROWS };
enum { BOTTOM = 1 << (ROWS - 1), ALL = (1 << ROWS) - 1 };
typedef struct {
    ichor_IchorViewport state;
    ichor_IchorCell cells[SIZE];
} Reader;

static uint64_t handle;

static void feed(const char *s) {
    assert(ichor_feed(handle, (const uint8_t *)s, strlen(s)));
}

// Return a logical dirty mask (bit 0 = first row), checking every physical slot.
static unsigned read_at(Reader *r, uint32_t offset) {
    ichor_IchorStatus status;
    ichor_IchorView active, view;
    uint64_t rev = ichor_active_view(handle, &active);
    assert(rev && ichor_status(handle, &status) == rev);
    uint32_t w = active.cols, h = active.rows;
    assert(w <= COLS && h <= ROWS && offset <= active.history_rows);
    uint8_t dirty[ROWS];
    memset(dirty, 0xff, sizeof dirty);
    Reader old = *r;
    // Tag every scalar so even a redundant write to a clean slot is detectable.
    for (unsigned i = 0; i < w * h; ++i) r->cells[i].scalar ^= 0x80000000u;
    assert(ichor_viewport_snapshot(handle, offset, &r->state, &view, r->cells,
                                   w * h, dirty, h) == rev);
    assert(r->state.revision == rev && r->state.archived == status.archived);
    assert(r->state.offset == offset && r->state.top < h);
    if (offset) active.cursor_visible = 0;
    assert(!memcmp(&view, &active, sizeof view));
    unsigned mask = 0;
    for (unsigned y = 0; y < h; ++y) {
        ichor_IchorCell ref[COLS];
        unsigned base = ((r->state.top + y) % h) * w;
        assert(ichor_read_row(handle, active.history_rows - offset + y, ref, w) == rev);
        assert(dirty[y] <= 1);
        if (dirty[y]) mask |= 1u << y;
        else {
            for (unsigned x = 0; x < w; ++x) r->cells[base + x].scalar ^= 0x80000000u;
            assert(!memcmp(r->cells + base, old.cells + base, w * sizeof *ref));
        }
        assert(!memcmp(r->cells + base, ref, w * sizeof *ref));
    }
    return mask;
}

static void reject(uint64_t t, uint32_t offset, size_t n, size_t rows) {
    Reader r = {0};
    ichor_IchorView view;
    uint8_t dirty[ROWS];
    assert(!ichor_viewport_snapshot(t, offset, &r.state, &view, r.cells, n, dirty, rows));
}

static uint32_t draw(void) {
    static uint32_t seed = 0x1c407u;
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}

int main(void) {
    assert(blood_thread_enter() == 0);
    handle = ichor_create(COLS, ROWS, HISTORY);
    assert(handle);
    Reader a = {0}, b = {0};
    reject(0, 0, SIZE, ROWS);
    reject(handle, 0, SIZE - 1, ROWS);
    reject(handle, 0, SIZE, ROWS - 1);
    reject(handle, 1, SIZE, ROWS);
    feed("a\r\nb\r\nc\r\nd\r\n\033[32m中é\033[0m");
    assert(read_at(&a, 0) == ALL && !read_at(&a, 0));
    for (unsigned i = 0; i < HISTORY * 3; ++i) {
        char line[16];
        snprintf(line, sizeof line, "\r\nline %u", i);
        feed(line);
        assert(read_at(&a, 0) == BOTTOM); // only the bottom, even after eviction
    }
    reject(handle, HISTORY + 1, SIZE, ROWS);
    reject(handle, UINT32_MAX, SIZE, ROWS);
    assert(read_at(&b, 2) == ALL);
    for (unsigned i = 1; i <= HISTORY; ++i) assert(read_at(&a, i) == 1);
    assert(read_at(&a, 0) == ALL && read_at(&a, HISTORY) == ALL);
    for (unsigned i = HISTORY; i; --i) assert(read_at(&a, i - 1) == BOTTOM);
    assert(!read_at(&b, 2));
    feed("\033[3;2H!\033[5;1H\r\nnew");
    assert(read_at(&a, 0) == (2 | BOTTOM));
    assert(read_at(&b, 3) == BOTTOM); // anchored, only the edit is visible
    feed("\033[2;4r\033[4;1H\nX\033[r");
    assert(read_at(&a, 0) == 14 && read_at(&b, 3) == BOTTOM);
    feed("\033[5H\r\nmore");
    assert(read_at(&a, 0) == BOTTOM && !read_at(&b, 4));
    feed("\033[H#\033[5H\r\nnext"); // edit the row about to enter history
    assert(read_at(&a, 0) == BOTTOM && read_at(&b, 5) == BOTTOM);
    feed("\033[3;6H\033[34mZ\033[m");
    assert(read_at(&a, 0) == 4 && !read_at(&b, 5));
    feed("\033[?25l\033[H");
    assert(!read_at(&a, 0));
    read_at(&b, 0); // same offset and dimensions on both sides of the round trip
    assert(ichor_resize(handle, 7, 3) && read_at(&a, 0) == 7);
    assert(ichor_resize(handle, COLS, ROWS));
    assert(read_at(&a, 0) == ALL && read_at(&b, 0) == ALL);
    assert(ichor_resize(handle, COLS, 3));
    assert(ichor_resize(handle, COLS, ROWS));
    assert(read_at(&a, 0) == ALL && read_at(&b, 0) == ALL);
    feed("\033[?1049halt");
    assert(read_at(&a, 0) == ALL);
    reject(handle, 1, SIZE, ROWS);
    feed("\033[?1049l");
    assert(read_at(&a, 0) == ALL && read_at(&b, 0) == ALL);
    feed("\033[5H\r\nhistory");
    read_at(&b, 1);
    feed("\033[3J");
    reject(handle, 1, SIZE, ROWS);
    read_at(&b, 0);
    feed("\033creset");
    assert(read_at(&a, 0) == ALL && read_at(&b, 0) == ALL);

    const char *ops[] = {"\033[5H\r\nA", "\033[S", "\033[2S", "\033[T", "\033[3;4H!",
        "\033[2;4r\033[S\033[r", "\033[2;4r\033[T\033[r", "\033[31m界\033[m",
        "\033[2H\033[L", "\033[3H\033[M", "\033[2K", "\033[3J", "\r\n", ""};
    for (unsigned i = 0; i < 512; ++i) {
        feed(ops[draw() % (sizeof ops / sizeof *ops)]);
        ichor_IchorStatus s;
        assert(ichor_status(handle, &s));
        Reader *r = draw() & 1 ? &a : &b;
        uint32_t offset = draw() % (s.history_rows + 1);
        read_at(r, offset);
        assert(!read_at(r, offset));
    }
    assert(ichor_destroy(handle));
    reject(handle, 0, SIZE, ROWS);
    blood_thread_leave();
    puts("PASS: viewport ring, dirty slots, independent readers and 512 seeded steps");
}
