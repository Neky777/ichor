/*
 * Deterministic modeled CLI terminal fixtures for the headless ICHOR C ABI.
 *
 * These streams are synthetic scripts written for this check. They are NOT
 * recordings, captures or layout reproductions of Codex, Claude Code,
 * OpenCode, Grok CLI or Vim. Each name only labels the kind of terminal
 * traffic being modeled: alternate buffers, prompt redraws, prompt-safe
 * scrolling, cursor overwrites, ANSI attributes, bracketed-paste mode,
 * UTF-8 clusters and full-screen editing. Assertions check ICHOR screen,
 * cell, cluster, cursor and mode state, not vendor layouts.
 *
 * No agent is started; no network, credentials or personal data are used.
 *
 * Example (with the static library built outside the source tree):
 *   cc -std=c11 -O2 -Wall -Wextra -I<dir-with-ichor.h> tests/agent_cli.c \
 *      <dir>/libichor.a -o /tmp/agent-cli-test && /tmp/agent-cli-test
 */

#include "ichor.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { COLS = 48, ROWS = 12, HISTORY = 16 };

#define CHECK(cond) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
        return 0; \
    } \
} while (0)

static uint32_t palette(uint32_t index) { return 0x01000000u | index; }

static uint32_t rgb(uint32_t r, uint32_t g, uint32_t b) {
    return 0x02000000u | (r << 16) | (g << 8) | b;
}

static void feed(uint64_t h, const char *text) {
    size_t len = strlen(text);
    if (len == 0 || ichor_feed(h, (const uint8_t *)text, len) == 0) {
        fprintf(stderr, "FATAL: terminal feed refused\n");
        exit(1);
    }
}

/* Row cells expose the base scalar; complete clusters beyond one scalar come
   from ichor_cluster at the same physical ordinal. */
static void encode_row(uint64_t h, uint32_t ordinal, int primary,
                       const ichor_IchorCell *cells, char *out, size_t cap) {
    size_t len = 0;
    for (uint32_t x = 0; x < COLS; x++) {
        uint32_t base = cells[x].scalar;
        if (base == 0) continue; /* continuation cell of a wide glyph */
        uint32_t scalars[16] = {base};
        uint64_t count = 1;
        if (cells[x].mark != 0) {
            uint32_t full[16] = {0};
            uint64_t n = primary
                ? ichor_primary_cluster(h, ordinal, x, full, 16)
                : ichor_cluster(h, ordinal, x, full, 16);
            if (n > 0) {
                count = n;
                for (uint64_t i = 0; i < n; i++) scalars[i] = full[i];
            }
        }
        for (uint64_t i = 0; i < count; i++) {
            uint32_t c = scalars[i];
            if (c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF)) c = 0xFFFD;
            unsigned char b[4];
            size_t n;
            if (c <= 0x7F) {
                b[0] = (unsigned char)c;
                n = 1;
            } else if (c <= 0x7FF) {
                b[0] = (unsigned char)(0xC0 | (c >> 6));
                b[1] = (unsigned char)(0x80 | (c & 0x3F));
                n = 2;
            } else if (c <= 0xFFFF) {
                b[0] = (unsigned char)(0xE0 | (c >> 12));
                b[1] = (unsigned char)(0x80 | ((c >> 6) & 0x3F));
                b[2] = (unsigned char)(0x80 | (c & 0x3F));
                n = 3;
            } else {
                b[0] = (unsigned char)(0xF0 | (c >> 18));
                b[1] = (unsigned char)(0x80 | ((c >> 12) & 0x3F));
                b[2] = (unsigned char)(0x80 | ((c >> 6) & 0x3F));
                b[3] = (unsigned char)(0x80 | (c & 0x3F));
                n = 4;
            }
            if (len + n >= cap) break;
            memcpy(out + len, b, n);
            len += n;
        }
    }
    while (len > 0 && out[len - 1] == ' ') len--;
    out[len] = '\0';
}

static int read_active_row(uint64_t h, uint32_t y, ichor_IchorCell *cells) {
    ichor_IchorView v = {0};
    if (!ichor_active_view(h, &v) || y >= v.rows) return 0;
    return ichor_read_row(h, v.history_rows + y, cells, COLS) != 0;
}

static int expect_row(uint64_t h, uint32_t y, const char *want) {
    ichor_IchorView v = {0};
    ichor_IchorCell cells[COLS];
    char got[COLS * 4 + 1];
    if (!ichor_active_view(h, &v) || y >= v.rows ||
        !ichor_read_row(h, v.history_rows + y, cells, COLS)) {
        fprintf(stderr, "  active row %u unreadable\n", y);
        return 0;
    }
    encode_row(h, v.history_rows + y, 0, cells, got, sizeof got);
    if (strcmp(got, want) != 0) {
        fprintf(stderr, "  active row %u: got \"%s\", want \"%s\"\n", y, got, want);
        return 0;
    }
    return 1;
}

static int expect_primary_row(uint64_t h, uint32_t y, const char *want) {
    ichor_IchorView pv = {0};
    ichor_IchorCell cells[COLS];
    char got[COLS * 4 + 1];
    if (!ichor_primary_view(h, &pv) || y >= pv.rows ||
        !ichor_read_primary_row(h, pv.history_rows + y, cells, COLS)) {
        fprintf(stderr, "  primary row %u unreadable\n", y);
        return 0;
    }
    encode_row(h, pv.history_rows + y, 1, cells, got, sizeof got);
    if (strcmp(got, want) != 0) {
        fprintf(stderr, "  primary row %u: got \"%s\", want \"%s\"\n", y, got, want);
        return 0;
    }
    return 1;
}

static int cluster_is(uint64_t h, uint32_t y, uint32_t col, const uint32_t *want, uint64_t n) {
    ichor_IchorView v = {0};
    uint32_t got[16] = {0};
    if (!ichor_active_view(h, &v)) return 0;
    uint64_t count = ichor_cluster(h, v.history_rows + y, col, got, 16);
    if (count != n) {
        fprintf(stderr, "  cluster row %u col %u: got %llu scalars, want %llu\n",
                y, col, (unsigned long long)count, (unsigned long long)n);
        return 0;
    }
    for (uint64_t i = 0; i < n; i++) {
        if (got[i] != want[i]) {
            fprintf(stderr, "  cluster row %u col %u scalar %llu: got U+%04X, want U+%04X\n",
                    y, col, (unsigned long long)i, got[i], want[i]);
            return 0;
        }
    }
    return 1;
}

static int fixture_codex_style(void) {
    uint64_t h = ichor_create(COLS, ROWS, HISTORY);
    CHECK(h != 0);

    feed(h, "$ ichor --status\r\nready\r\n");
    ichor_IchorView v = {0};
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 0 && v.cols == COLS && v.rows == ROWS && v.history_rows == 0);
    CHECK(v.cursor_x == 0 && v.cursor_y == 2 && v.cursor_visible == 1);
    uint64_t primary_rev = ichor_active_view(h, &v);
    CHECK(primary_rev != 0);

    /* Modeled Codex-style traffic: alt screen, hidden cursor, bracketed paste. */
    feed(h, "\x1b[?1049h\x1b[?25l\x1b[?2004h");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 1 && v.cursor_x == 0 && v.cursor_y == 0 && v.cursor_visible == 0);
    CHECK(v.history_rows == 0);
    ichor_IchorStatus st = {0};
    CHECK(ichor_status(h, &st) != 0);
    CHECK(st.alternate == 1 && st.bracketed_paste == 1);
    CHECK(st.application_cursor == 0 && st.history_rows == 0);
    CHECK(ichor_input_modes(h) == 0);

    feed(h, "\x1b[1;1H\x1b[1;38;2;255;120;80mCODEX\x1b[0m  \x1b[2mworking\x1b[0m");
    CHECK(expect_row(h, 0, "CODEX  working"));

    ichor_IchorView snap_view = {0};
    ichor_IchorCell snap[COLS * ROWS];
    uint8_t snap_dirty[ROWS];
    uint64_t since = ichor_snapshot(h, 0, &snap_view, snap, COLS * ROWS, snap_dirty, ROWS);
    CHECK(since != 0);
    CHECK(snap_view.alternate == 1 && snap_view.cursor_x == 14 && snap_view.cursor_y == 0);
    CHECK(snap_view.cursor_visible == 0 && snap_view.history_rows == 0);
    CHECK(snap[0].scalar == 'C' && snap[0].fg == rgb(255, 120, 80) && snap[0].flags == 1);
    CHECK(snap[5].scalar == ' ' && snap[5].fg == 0 && snap[5].flags == 0);
    CHECK(snap[7].scalar == 'w' && snap[7].fg == 0 && snap[7].flags == 2);
    CHECK(snap[13].scalar == 'g' && snap[13].flags == 2);

    /* A cursor-only move updates the view without dirtying any row. */
    feed(h, "\x1b[1B");
    ichor_IchorView dv = {0};
    uint8_t changes[ROWS];
    memset(changes, 0xAA, sizeof changes);
    uint64_t now = ichor_changes(h, since, &dv, changes, ROWS);
    CHECK(now > since);
    CHECK(dv.alternate == 1 && dv.cursor_x == 14 && dv.cursor_y == 1 && dv.cursor_visible == 0);
    for (uint32_t y = 0; y < ROWS; y++) CHECK(changes[y] == 0);

    /* Status redraw: a longer spinner is replaced by a shorter result. */
    feed(h, "\x1b[5;1H\x1b[2K\x1b[36mThinking\x1b[0m");
    feed(h, "\r\x1b[2K\x1b[32mDone\x1b[0m");
    CHECK(expect_row(h, 4, "Done"));
    ichor_IchorCell cells[COLS];
    CHECK(read_active_row(h, 4, cells));
    CHECK(cells[0].scalar == 'D' && cells[0].fg == palette(2) && cells[0].flags == 0);
    CHECK(cells[3].scalar == 'e' && cells[3].fg == palette(2));
    CHECK(cells[4].scalar == ' ' && cells[4].fg == 0 && cells[4].bg == 0);
    CHECK(cells[8].scalar == ' ');

    /* Protected prompt: the draft sits below a six-row scroll region, so log
       lines churn inside the region while the prompt row stays untouched. */
    feed(h, "\x1b[12;1H> draft prompt");
    feed(h, "\x1b[6;11r");
    feed(h, "\x1b[6;1Hlog 1\r\nlog 2\r\nlog 3\r\nlog 4\r\nlog 5\r\nlog 6\r\nlog 7\r\nlog 8");
    CHECK(expect_row(h, 0, "CODEX  working"));
    CHECK(expect_row(h, 4, "Done"));
    CHECK(expect_row(h, 5, "log 3"));
    CHECK(expect_row(h, 6, "log 4"));
    CHECK(expect_row(h, 7, "log 5"));
    CHECK(expect_row(h, 8, "log 6"));
    CHECK(expect_row(h, 9, "log 7"));
    CHECK(expect_row(h, 10, "log 8"));
    CHECK(expect_row(h, 11, "> draft prompt"));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 5 && v.cursor_y == 10);

    /* Redrawing the prompt row leaves the log region above it intact. */
    feed(h, "\x1b[12;1H\x1b[2K> ship it");
    CHECK(expect_row(h, 5, "log 3"));
    CHECK(expect_row(h, 10, "log 8"));
    CHECK(expect_row(h, 11, "> ship it"));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 9 && v.cursor_y == 11);

    /* The hidden primary screen is readable without switching buffers. */
    ichor_IchorView pv = {0};
    CHECK(ichor_primary_view(h, &pv) != 0);
    CHECK(pv.alternate == 0 && pv.cols == COLS && pv.rows == ROWS && pv.history_rows == 0);
    CHECK(pv.cursor_x == 0 && pv.cursor_y == 2 && pv.cursor_visible == 1);
    CHECK(expect_primary_row(h, 0, "$ ichor --status"));
    CHECK(expect_primary_row(h, 1, "ready"));
    CHECK(expect_primary_row(h, 2, ""));
    CHECK(expect_primary_row(h, 4, ""));
    CHECK(expect_primary_row(h, 11, ""));

    feed(h, "\x1b[?2004l\x1b[?25h\x1b[?1049l");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 0 && v.cursor_x == 0 && v.cursor_y == 2 && v.cursor_visible == 1);
    CHECK(v.history_rows == 0);
    CHECK(expect_row(h, 0, "$ ichor --status"));
    CHECK(expect_row(h, 1, "ready"));
    CHECK(expect_row(h, 2, ""));
    CHECK(expect_row(h, 4, ""));
    CHECK(expect_row(h, 5, ""));
    CHECK(expect_row(h, 11, ""));
    CHECK(read_active_row(h, 0, cells));
    CHECK(cells[0].scalar == '$' && cells[0].fg == 0 && cells[0].flags == 0);
    memset(&st, 0, sizeof st);
    CHECK(ichor_status(h, &st) != 0);
    CHECK(st.alternate == 0 && st.bracketed_paste == 0 && st.history_rows == 0);
    memset(changes, 0xAA, sizeof changes);
    CHECK(ichor_changes(h, primary_rev, &dv, changes, ROWS) > primary_rev);
    for (uint32_t y = 0; y < ROWS; y++) CHECK(changes[y] == 1);

    CHECK(ichor_finish(h) != 0);
    CHECK(ichor_destroy(h) == 1);
    return 1;
}

static int fixture_claude_style(void) {
    uint64_t h = ichor_create(COLS, ROWS, HISTORY);
    CHECK(h != 0);
    feed(h, "~/project\r\n$ claude\r\n");
    feed(h, "\x1b[?1049h\x1b[?2004h\x1b[?25l");
    ichor_IchorView v = {0};
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 1 && v.cursor_visible == 0 && v.cursor_x == 0 && v.cursor_y == 0);
    CHECK(v.history_rows == 0);

    /* Modeled Claude Code-style traffic: styled diff rows and 24-bit color. */
    feed(h, "\x1b[1;1H\x1b[1;3;38;2;215;119;87m● Claude\x1b[0m");
    CHECK(expect_row(h, 0, "● Claude"));
    ichor_IchorCell cells[COLS];
    CHECK(read_active_row(h, 0, cells));
    CHECK(cells[0].scalar == 0x25CF && cells[0].fg == rgb(215, 119, 87) && cells[0].flags == 5);
    CHECK(cells[1].scalar == ' ' && cells[1].fg == rgb(215, 119, 87) && cells[1].flags == 5);
    CHECK(cells[2].scalar == 'C' && cells[2].fg == rgb(215, 119, 87) && cells[2].flags == 5);
    CHECK(cells[8].scalar == ' ' && cells[8].fg == 0 && cells[8].flags == 0);

    feed(h, "\x1b[2;1H\x1b[48;2;0;40;20m+ added\x1b[0m");
    CHECK(expect_row(h, 1, "+ added"));
    CHECK(read_active_row(h, 1, cells));
    CHECK(cells[0].scalar == '+' && cells[0].bg == rgb(0, 40, 20));
    CHECK(cells[0].fg == 0 && cells[0].flags == 0);
    CHECK(cells[6].scalar == 'd' && cells[6].bg == rgb(0, 40, 20));
    CHECK(cells[7].scalar == ' ' && cells[7].bg == 0);

    feed(h, "\x1b[3;1H\x1b[48;2;60;10;10m- removed\x1b[0m");
    CHECK(expect_row(h, 2, "- removed"));
    CHECK(read_active_row(h, 2, cells));
    CHECK(cells[0].scalar == '-' && cells[0].bg == rgb(60, 10, 10));

    /* A long status line is redrawn shorter with erase-line. */
    feed(h, "\x1b[5;1H\x1b[33m⏳ running…\x1b[0m");
    feed(h, "\x1b[5;1H\x1b[2K\x1b[32m✓ done\x1b[0m");
    CHECK(expect_row(h, 4, "✓ done"));
    CHECK(read_active_row(h, 4, cells));
    CHECK(cells[0].scalar == 0x2713 && cells[0].fg == palette(2) && cells[0].flags == 0);
    CHECK(cells[5].scalar == 'e' && cells[5].fg == palette(2));
    CHECK(cells[6].scalar == ' ' && cells[6].fg == 0 && cells[6].bg == 0);
    CHECK(cells[10].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 6 && v.cursor_y == 4);

    /* Middle-of-line overwrite keeps surrounding cells. */
    feed(h, "\x1b[6;1Habcdef\x1b[6;3HXY");
    CHECK(expect_row(h, 5, "abXYef"));
    CHECK(read_active_row(h, 5, cells));
    CHECK(cells[0].scalar == 'a' && cells[1].scalar == 'b');
    CHECK(cells[2].scalar == 'X' && cells[3].scalar == 'Y');
    CHECK(cells[4].scalar == 'e' && cells[5].scalar == 'f' && cells[6].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 4 && v.cursor_y == 5);

    /* UTF-8: combining acute, CJK wide cells, and a ZWJ emoji with skin tone. */
    feed(h, "\x1b[7;1H" "e\xcc\x81 京都 👩🏽‍💻 ok");
    CHECK(expect_row(h, 6, "e\xcc\x81 京都 👩🏽‍💻 ok"));
    CHECK(read_active_row(h, 6, cells));
    CHECK(cells[0].scalar == 'e' && cells[0].mark == 0x301);
    CHECK(cells[1].scalar == ' ');
    CHECK(cells[2].scalar == 0x4EAC && cells[3].scalar == 0);
    CHECK(cells[4].scalar == 0x90FD && cells[5].scalar == 0);
    CHECK(cells[6].scalar == ' ');
    CHECK(cells[7].scalar == 0x1F469 && cells[8].scalar == 0);
    CHECK(cells[7].mark == 0x1F3FD);
    CHECK(cells[9].scalar == ' ' && cells[10].scalar == 'o' && cells[11].scalar == 'k');
    CHECK(cells[12].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.cursor_x == 12 && v.cursor_y == 6 && v.history_rows == 0);
    const uint32_t acute[] = {'e', 0x301};
    const uint32_t kyo[] = {0x4EAC};
    const uint32_t to[] = {0x90FD};
    const uint32_t worker[] = {0x1F469, 0x1F3FD, 0x200D, 0x1F4BB};
    CHECK(cluster_is(h, 6, 0, acute, 2));
    CHECK(cluster_is(h, 6, 2, kyo, 1));
    CHECK(cluster_is(h, 6, 3, NULL, 0));
    CHECK(cluster_is(h, 6, 4, to, 1));
    CHECK(cluster_is(h, 6, 7, worker, 4));
    CHECK(cluster_is(h, 6, 8, NULL, 0));
    uint32_t shortbuf[2] = {0xDEADu, 0xBEEFu};
    CHECK(ichor_cluster(h, 6, 7, shortbuf, 2) == 0);
    CHECK(shortbuf[0] == 0xDEADu && shortbuf[1] == 0xBEEFu);

    /* Modeled bracketed-paste payload: ICHOR renders the pasted lines and
       tracks mode 2004; paste sanitization/encoding belongs to the view. */
    feed(h, "\x1b[10;1Hpaste one\r\npaste two");
    CHECK(expect_row(h, 9, "paste one"));
    CHECK(expect_row(h, 10, "paste two"));
    CHECK(expect_row(h, 8, ""));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 9 && v.cursor_y == 10);
    ichor_IchorStatus st = {0};
    CHECK(ichor_status(h, &st) != 0 && st.bracketed_paste == 1 && st.alternate == 1);
    feed(h, "\x1b[?25h");
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_visible == 1);

    feed(h, "\x1b[?2004l\x1b[?1049l");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 0 && v.cursor_x == 0 && v.cursor_y == 2 && v.cursor_visible == 1);
    CHECK(v.history_rows == 0);
    CHECK(expect_row(h, 0, "~/project"));
    CHECK(expect_row(h, 1, "$ claude"));
    CHECK(expect_row(h, 2, ""));
    CHECK(expect_row(h, 4, ""));
    CHECK(expect_row(h, 5, ""));
    CHECK(expect_row(h, 6, ""));
    CHECK(expect_row(h, 9, ""));
    CHECK(expect_row(h, 10, ""));
    memset(&st, 0, sizeof st);
    CHECK(ichor_status(h, &st) != 0);
    CHECK(st.bracketed_paste == 0 && st.alternate == 0 && st.history_rows == 0);
    CHECK(ichor_finish(h) != 0);
    CHECK(ichor_destroy(h) == 1);
    return 1;
}

static int fixture_opencode_style(void) {
    uint64_t h = ichor_create(COLS, ROWS, HISTORY);
    CHECK(h != 0);
    feed(h, "shell\r\n");
    feed(h, "\x1b[?1049h\x1b[?25l\x1b[?2026h");
    /* Mode 2026 is not implemented; it must be ignored without side effects. */
    feed(h, "\x1b[1;1H\x1b[1;35mopencode\x1b[0m\x1b[?2026l");
    CHECK(expect_row(h, 0, "opencode"));
    ichor_IchorCell cells[COLS];
    CHECK(read_active_row(h, 0, cells));
    CHECK(cells[0].scalar == 'o' && cells[0].fg == palette(5) && cells[0].flags == 1);
    CHECK(cells[7].scalar == 'e' && cells[7].fg == palette(5) && cells[7].flags == 1);
    CHECK(ichor_input_modes(h) == 0);
    ichor_IchorView v = {0};
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 1 && v.cursor_visible == 0 && v.cursor_x == 8 && v.cursor_y == 0);

    /* Modeled OpenCode-style composer: dim border, prompt row, saved cursor. */
    feed(h, "\x1b[12;1H\x1b[2m│\x1b[0m > draft");
    CHECK(expect_row(h, 11, "│ > draft"));
    CHECK(read_active_row(h, 11, cells));
    CHECK(cells[0].scalar == 0x2502 && cells[0].flags == 2 && cells[0].fg == 0);
    CHECK(cells[1].scalar == ' ' && cells[1].flags == 0);
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 9 && v.cursor_y == 11);
    feed(h, "\x1b" "7");

    /* Redraw output above the composer, then restore the exact draft cursor. */
    feed(h, "\x1b[3;1Hbuild started\x1b[4;1Htests 3/10  (running)");
    feed(h, "\x1b[4;1Htests 10/10\x1b[K");
    CHECK(expect_row(h, 2, "build started"));
    CHECK(expect_row(h, 3, "tests 10/10"));
    CHECK(read_active_row(h, 3, cells));
    CHECK(cells[11].scalar == ' ' && cells[12].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 11 && v.cursor_y == 3);
    feed(h, "\x1b" "8");
    CHECK(expect_row(h, 11, "│ > draft"));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 9 && v.cursor_y == 11);

    /* Draft edit: append, delete, backspace two scalars, delete two, retype. */
    feed(h, "!");
    CHECK(expect_row(h, 11, "│ > draft!"));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 10 && v.cursor_y == 11);
    feed(h, "\b\x1b[P");
    CHECK(expect_row(h, 11, "│ > draft"));
    CHECK(read_active_row(h, 11, cells));
    CHECK(cells[9].scalar == ' ' && cells[8].scalar == 't');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 9 && v.cursor_y == 11);
    feed(h, "\b\b\x1b[2P");
    CHECK(expect_row(h, 11, "│ > dra"));
    CHECK(read_active_row(h, 11, cells));
    CHECK(cells[7].scalar == ' ' && cells[8].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 7 && v.cursor_y == 11);
    feed(h, "ft");
    CHECK(expect_row(h, 11, "│ > draft"));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 9 && v.cursor_y == 11);

    /* Insert mode, delete characters and erase characters inside a line. */
    feed(h, "\x1b[7;1Hbase\x1b[7;3H\x1b[4hXY\x1b[4l");
    CHECK(expect_row(h, 6, "baXYse"));
    CHECK(read_active_row(h, 6, cells));
    CHECK(cells[0].scalar == 'b' && cells[2].scalar == 'X' && cells[3].scalar == 'Y');
    CHECK(cells[4].scalar == 's' && cells[5].scalar == 'e');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 4 && v.cursor_y == 6);
    feed(h, "\x1b[7;2H\x1b[2P");
    CHECK(expect_row(h, 6, "bYse"));
    CHECK(read_active_row(h, 6, cells));
    CHECK(cells[0].scalar == 'b' && cells[1].scalar == 'Y' && cells[2].scalar == 's');
    CHECK(cells[3].scalar == 'e' && cells[4].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 1 && v.cursor_y == 6);
    feed(h, "\x1b[7;2H\x1b[2X");
    CHECK(expect_row(h, 6, "b  e"));
    CHECK(read_active_row(h, 6, cells));
    CHECK(cells[0].scalar == 'b' && cells[1].scalar == ' ' && cells[2].scalar == ' ');
    CHECK(cells[3].scalar == 'e' && cells[4].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 1 && v.cursor_y == 6);
    CHECK(ichor_input_modes(h) == 0);

    feed(h, "\x1b[?25h");
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_visible == 1);
    feed(h, "\x1b[?1049l");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 0 && v.cursor_x == 0 && v.cursor_y == 1 && v.cursor_visible == 1);
    CHECK(v.history_rows == 0);
    CHECK(expect_row(h, 0, "shell"));
    CHECK(expect_row(h, 1, ""));
    CHECK(expect_row(h, 2, ""));
    CHECK(expect_row(h, 3, ""));
    CHECK(expect_row(h, 6, ""));
    CHECK(expect_row(h, 11, ""));
    CHECK(ichor_finish(h) != 0);
    CHECK(ichor_destroy(h) == 1);
    return 1;
}

static int fixture_grok_style(void) {
    uint64_t h = ichor_create(COLS, ROWS, HISTORY);
    CHECK(h != 0);
    feed(h, "term\r\n");
    feed(h, "\x1b[?1049h\x1b[?25l");

    /* Modeled Grok CLI-style traffic: OSC 133 phases, 256-color and redraw. */
    feed(h, "\x1b]133;A\x07\x1b[1;1H\x1b[38;5;39m>\x1b[0m ");
    CHECK(expect_row(h, 0, ">"));
    ichor_IchorView v = {0};
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 2 && v.cursor_y == 0);
    ichor_IchorCell cells[COLS];
    CHECK(read_active_row(h, 0, cells));
    CHECK(cells[0].scalar == '>' && cells[0].fg == palette(39) && cells[0].flags == 0);
    CHECK(cells[1].scalar == ' ' && cells[1].fg == 0);

    feed(h, "\x1b]133;B\x07");
    feed(h, "explain");
    CHECK(expect_row(h, 0, "> explain"));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 9 && v.cursor_y == 0);

    feed(h, "\x1b]133;C\x07");
    feed(h, "\r\x1b[2K\x1b[90m⠋ thinking\x1b[0m");
    feed(h, "\r\x1b[2K\x1b[38;5;214m⠿ done\x1b[0m");
    CHECK(expect_row(h, 0, "⠿ done"));
    CHECK(read_active_row(h, 0, cells));
    CHECK(cells[0].scalar == 0x283F && cells[0].fg == palette(214) && cells[0].flags == 0);
    CHECK(cells[5].scalar == 'e' && cells[5].fg == palette(214));
    CHECK(cells[6].scalar == ' ' && cells[6].fg == 0 && cells[6].bg == 0);

    feed(h, "\x1b[3;1H\x1b[38;5;208;48;5;236mstatus\x1b[0m");
    CHECK(expect_row(h, 2, "status"));
    CHECK(read_active_row(h, 2, cells));
    CHECK(cells[0].scalar == 's' && cells[0].fg == palette(208) && cells[0].bg == palette(236));
    CHECK(cells[5].scalar == 's' && cells[5].fg == palette(208) && cells[5].bg == palette(236));
    CHECK(cells[6].scalar == ' ' && cells[6].fg == 0 && cells[6].bg == 0);

    feed(h, "\x1b[5;1H\x1b[1;4;7mWARN\x1b[0m");
    CHECK(expect_row(h, 4, "WARN"));
    CHECK(read_active_row(h, 4, cells));
    CHECK(cells[0].scalar == 'W' && cells[0].flags == (1 | 8 | 32));
    CHECK(cells[0].fg == 0 && cells[0].bg == 0);
    CHECK(cells[3].scalar == 'N' && cells[3].flags == (1 | 8 | 32));
    CHECK(cells[4].scalar == ' ' && cells[4].flags == 0);

    feed(h, "\x1b]133;D;7\x07");
    CHECK(ichor_command_mark(h) == (((7u + 1u) << 8) | 4u));
    uint32_t events[8] = {0};
    CHECK(ichor_command_events(h, 0, events, 8) == 4);
    CHECK(events[0] == 1 && events[1] == 2 && events[2] == 3 && events[3] == 0x804u);
    memset(events, 0, sizeof events);
    CHECK(ichor_command_events(h, 2, events, 8) == 4);
    CHECK(events[0] == 3 && events[1] == 0x804u);

    /* A new C clears the previous exit code; D;0 then records success. */
    feed(h, "\x1b]133;C\x07");
    CHECK(ichor_command_mark(h) == 3);
    feed(h, "\x1b]133;D;0\x07");
    CHECK(ichor_command_mark(h) == 0x104u);
    memset(events, 0, sizeof events);
    CHECK(ichor_command_events(h, 4, events, 8) == 6);
    CHECK(events[0] == 3 && events[1] == 0x104u);
    memset(events, 0, sizeof events);
    CHECK(ichor_command_events(h, 0, events, 8) == 6);
    CHECK(events[0] == 1 && events[4] == 3 && events[5] == 0x104u);

    feed(h, "\x1b[?25h\x1b[?1049l");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 0 && v.cursor_x == 0 && v.cursor_y == 1 && v.cursor_visible == 1);
    CHECK(v.history_rows == 0);
    CHECK(expect_row(h, 0, "term"));
    CHECK(expect_row(h, 1, ""));
    CHECK(expect_row(h, 2, ""));
    CHECK(expect_row(h, 4, ""));
    CHECK(ichor_command_mark(h) == 0x104u);
    memset(events, 0, sizeof events);
    CHECK(ichor_command_events(h, 5, events, 8) == 6 && events[0] == 0x104u);
    CHECK(ichor_finish(h) != 0);
    CHECK(ichor_destroy(h) == 1);
    return 1;
}

static int fixture_vim_style(void) {
    uint64_t h = ichor_create(COLS, ROWS, HISTORY);
    CHECK(h != 0);

    for (int i = 0; i < 15; i++) {
        char line[32];
        snprintf(line, sizeof line, "%shist %02d", i == 0 ? "" : "\r\n", i);
        feed(h, line);
    }
    ichor_IchorView v = {0};
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 0 && v.history_rows == 3 && v.cursor_x == 7 && v.cursor_y == 11);
    CHECK(expect_row(h, 0, "hist 03"));
    CHECK(expect_row(h, 11, "hist 14"));

    /* Modeled Vim-style traffic: alt screen, tilde column, edit, insert, status. */
    feed(h, "\x1b[?1049h\x1b[?25l");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 1 && v.history_rows == 0 && v.cursor_x == 0 && v.cursor_y == 0);
    CHECK(v.cursor_visible == 0);
    for (unsigned row = 2; row <= 12; row++) {
        char seq[48];
        snprintf(seq, sizeof seq, "\x1b[%u;1H\x1b[34m~\x1b[0m", row);
        feed(h, seq);
    }
    CHECK(expect_row(h, 2, "~"));
    ichor_IchorCell cells[COLS];
    CHECK(read_active_row(h, 2, cells));
    CHECK(cells[0].scalar == '~' && cells[0].fg == palette(4) && cells[0].flags == 0);

    feed(h, "\x1b[1;1Hhello world");
    CHECK(expect_row(h, 0, "hello world"));
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 11 && v.cursor_y == 0);
    feed(h, "!");
    CHECK(expect_row(h, 0, "hello world!"));
    feed(h, "\x1b[1;13H\x08\x1b[P");
    CHECK(expect_row(h, 0, "hello world"));
    CHECK(read_active_row(h, 0, cells));
    CHECK(cells[10].scalar == 'd' && cells[11].scalar == ' ' && cells[12].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 11 && v.cursor_y == 0);

    /* Open a blank line above the tildes with insert-line, then type UTF-8. */
    feed(h, "\x1b[2;1H\x1b[1L");
    CHECK(expect_row(h, 1, ""));
    CHECK(expect_row(h, 2, "~"));
    feed(h, "привет 京都");
    CHECK(expect_row(h, 1, "привет 京都"));
    CHECK(read_active_row(h, 1, cells));
    CHECK(cells[6].scalar == ' ' && cells[7].scalar == 0x4EAC && cells[8].scalar == 0);
    CHECK(cells[9].scalar == 0x90FD && cells[10].scalar == 0 && cells[11].scalar == ' ');
    CHECK(ichor_active_view(h, &v) != 0 && v.cursor_x == 11 && v.cursor_y == 1);
    const uint32_t kyo[] = {0x4EAC};
    CHECK(cluster_is(h, 1, 7, kyo, 1));
    CHECK(cluster_is(h, 1, 8, NULL, 0));

    /* Visual-style overwrite on a tilde row, with bold red text and reset. */
    feed(h, "\x1b[4;1Habcdef\x1b[4;3H\x1b[1;31mXY\x1b[0m");
    CHECK(expect_row(h, 3, "abXYef"));
    CHECK(read_active_row(h, 3, cells));
    CHECK(cells[0].scalar == 'a' && cells[0].fg == 0 && cells[0].flags == 0);
    CHECK(cells[2].scalar == 'X' && cells[2].fg == palette(1) && cells[2].flags == 1);
    CHECK(cells[3].scalar == 'Y' && cells[3].fg == palette(1) && cells[3].flags == 1);
    CHECK(cells[4].scalar == 'e' && cells[4].fg == 0 && cells[4].flags == 0);

    feed(h, "\x1b[12;1H\x1b[7m-- INSERT --\x1b[0m");
    CHECK(expect_row(h, 11, "-- INSERT --"));
    CHECK(read_active_row(h, 11, cells));
    CHECK(cells[0].scalar == '-' && cells[0].flags == 32 && cells[0].fg == 0);
    CHECK(expect_row(h, 10, "~"));
    feed(h, "\x1b[2;12H\x1b[?25h");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 1 && v.cursor_x == 11 && v.cursor_y == 1 && v.cursor_visible == 1);
    CHECK(v.history_rows == 0);

    ichor_IchorStatus st = {0};
    CHECK(ichor_status(h, &st) != 0);
    CHECK(st.alternate == 1 && st.bracketed_paste == 0 && st.history_rows == 0);
    CHECK(ichor_input_modes(h) == 0);

    /* Hidden primary keeps its history and cursor while the editor is active. */
    ichor_IchorView pv = {0};
    CHECK(ichor_primary_view(h, &pv) != 0);
    CHECK(pv.alternate == 0 && pv.cols == COLS && pv.rows == ROWS && pv.history_rows == 3);
    CHECK(pv.cursor_x == 7 && pv.cursor_y == 11 && pv.cursor_visible == 1);
    CHECK(expect_primary_row(h, 0, "hist 03"));
    CHECK(expect_primary_row(h, 1, "hist 04"));
    CHECK(expect_primary_row(h, 11, "hist 14"));

    CHECK(expect_row(h, 0, "hello world"));
    CHECK(expect_row(h, 1, "привет 京都"));
    CHECK(expect_row(h, 2, "~"));
    CHECK(expect_row(h, 3, "abXYef"));
    CHECK(expect_row(h, 4, "~"));
    CHECK(expect_row(h, 10, "~"));
    CHECK(expect_row(h, 11, "-- INSERT --"));

    feed(h, "\x1b[?1049l");
    CHECK(ichor_active_view(h, &v) != 0);
    CHECK(v.alternate == 0 && v.history_rows == 3 && v.cursor_x == 7 && v.cursor_y == 11);
    CHECK(v.cursor_visible == 1);
    CHECK(expect_row(h, 0, "hist 03"));
    CHECK(expect_row(h, 1, "hist 04"));
    CHECK(expect_row(h, 2, "hist 05"));
    CHECK(expect_row(h, 3, "hist 06"));
    CHECK(expect_row(h, 10, "hist 13"));
    CHECK(expect_row(h, 11, "hist 14"));
    memset(&st, 0, sizeof st);
    CHECK(ichor_status(h, &st) != 0);
    CHECK(st.alternate == 0 && st.history_rows == 3 && st.bracketed_paste == 0);
    CHECK(ichor_finish(h) != 0);
    CHECK(ichor_destroy(h) == 1);
    return 1;
}

int main(void) {
    if (blood_thread_enter() != 0) {
        fprintf(stderr, "FAIL: blood_thread_enter\n");
        return 1;
    }
    static const struct {
        const char *name;
        int (*run)(void);
    } fixtures[] = {
        {"modeled Codex-style: alt buffer, prompt redraw, protected prompt, paste mode", fixture_codex_style},
        {"modeled Claude Code-style: alt buffer, ANSI, overwrite, UTF-8 clusters, paste payload", fixture_claude_style},
        {"modeled OpenCode-style: alt buffer, sync markers, save/restore, draft edit, insert/delete", fixture_opencode_style},
        {"modeled Grok CLI-style: alt buffer, 256-color, redraw, OSC 133 events", fixture_grok_style},
        {"modeled Vim-style: alt buffer, editing, insert-line, status line, primary restore", fixture_vim_style},
    };
    for (size_t i = 0; i < sizeof fixtures / sizeof fixtures[0]; i++) {
        if (!fixtures[i].run()) {
            fprintf(stderr, "FAIL: %s\n", fixtures[i].name);
            blood_thread_leave();
            return 1;
        }
        printf("PASS: %s\n", fixtures[i].name);
    }
    blood_thread_leave();
    printf("PASS: 5 deterministic modeled CLI fixtures (no agents, network or real sessions)\n");
    return 0;
}
