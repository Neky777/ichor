#include "ichor.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(blood_thread_enter() == 0);
    assert(!ichor_create(0, 1, 0));
    uint64_t t = ichor_create(8, 2, 4);
    assert(t && !ichor_resize(t, 8, 0));
    ichor_IchorView view = {0};
    ichor_IchorCell cells[16] = {0};
    uint8_t dirty[2] = {0};
    assert(!ichor_snapshot(t, 0, &view, cells, 15, dirty, 2));
    assert(!ichor_snapshot(t, 0, &view, cells, 16, dirty, 1));
    const uint8_t input[] = "\033[32mA\033[0m";
    assert(ichor_feed(t, input, sizeof input - 1));
    uint64_t since = ichor_snapshot(t, 0, &view, cells, 16, dirty, 2);
    assert(since && dirty[0] && dirty[1] && cells[0].fg == 0x01000002 && cells[0].scalar == 'A');
    const uint8_t update[] = "\r\n\033[48;2;1;2;3mZ";
    assert(ichor_feed(t, update, sizeof update - 1));
    assert(!ichor_changes(t, since, &view, dirty, 1));
    uint64_t current = ichor_changes(t, since, &view, dirty, 2);
    assert(current > since && !dirty[0] && dirty[1] && view.cursor_y == 1);
    assert(ichor_read_row(t, view.history_rows + 1, cells, 8) == current);
    assert(cells[0].scalar == 'Z' && cells[0].bg == 0x02010203);
    assert(ichor_changes(t, current, &view, dirty, 2) == current && !dirty[0] && !dirty[1]);
    assert(ichor_changes(t, current + 1, &view, dirty, 2) == current && dirty[0] && dirty[1]);
    cells[0].scalar = '!';
    assert(ichor_snapshot(t, since, &view, cells, 16, dirty, 2) > since);
    assert(!dirty[0] && dirty[1] && cells[0].scalar == '!' && cells[8].bg == 0x02010203);
    assert(ichor_snapshot(t, 0, &view, cells, 16, dirty, 2));
    assert(cells[0].scalar == 'A' && view.cursor_y == 1);
    assert(ichor_finish(t) && ichor_destroy(t));
    uint64_t next = ichor_create(8,2,0);
    assert(next && next != t && !ichor_changes(t, 0, &view, dirty, 2) && !ichor_feed(t, input, 1) && !ichor_destroy(t));
    assert(ichor_destroy(next));
    blood_thread_leave();
    puts("PASS: native handles, snapshot bounds, incremental rows and styles");
}
