// Independent ICHOR terminals receiving concurrent synthetic agent CLI output.
// Geometry 120x32 with 1200 history rows; rendering is excluded. Each session
// owns its own PTY pair, ICHOR handle, view, cell buffer and dirty rows. The
// harness verifies every session's footer updates and final visible frame.
#include "ichor.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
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

enum {
    MAX_SESSIONS = 30,
    COLS = 120,
    ROWS = 32,
    HISTORY = 1200,
    SCROLL_ROWS = 30,
    CHUNKS = 48,
    PASSES = 5,
    PROBES = CHUNKS * PASSES,
    TARGET_CHUNK = 4096,
    PREFILL_LINES = 1300,
    READ_CHUNK = 8192,
};

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
} Buffer;

typedef struct {
    double p50, p95, p99, max;
} Summary;

typedef struct {
    int index;
    int master_fd;
    int slave_fd;
    uint64_t handle;
    uint64_t revision;
    ichor_IchorView view;
    ichor_IchorCell cells[COLS * ROWS];
    uint8_t dirty[ROWS];
    char expected_rows[ROWS][512];
    uint8_t final_bytes[8192];
    size_t final_len;
    pthread_t thread;
    _Atomic uint64_t probe_ns[PROBES + 1];
    _Atomic size_t written;
    _Atomic bool done;
    _Atomic bool final_ack;
    size_t received;
    int observed_probe;
    double latency_ms[PROBES];
    int latency_count;
    bool verified;
    double active_s;
    char error[160];
} Session;

static Session sessions[MAX_SESSIONS];
static int session_count;
static Buffer chunks[CHUNKS];
static Buffer prefill;
static uint8_t setup_bytes[64];
static size_t setup_len;
static pthread_mutex_t gate_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gate_ready = PTHREAD_COND_INITIALIZER;
static pthread_cond_t gate_go = PTHREAD_COND_INITIALIZER;
static int gate_ready_count;
static bool gate_open;
static const char *const tool_names[] = {
    "read_file", "edit_file", "run_tests", "search_code", "apply_patch", "compile"
};
static const char *const mixed_notes[] = {
    "Сборка 京都 ✓", "Проверка строки · café\xcc\x81", "Агент обновил статус",
    "План задачи | テスト | ready", "Дифф применён ✓ 42 ms",
};

static void fail(const char *what) {
    fprintf(stderr, "multisession: %s (errno %d)\n", what, errno);
    exit(1);
}

static void require(bool ok, const char *what) {
    if (!ok) fail(what);
}

static uint64_t now_ns(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) fail("clock_gettime");
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static long peak_rss_bytes(void) {
    struct rusage usage;
    require(getrusage(RUSAGE_SELF, &usage) == 0, "getrusage");
#ifdef __APPLE__
    return usage.ru_maxrss;
#else
    return usage.ru_maxrss * 1024L;
#endif
}

static void buffer_reserve(Buffer *b, size_t extra) {
    if (b->len + extra <= b->cap) return;
    size_t cap = b->cap ? b->cap : 256;
    while (cap < b->len + extra) {
        require(cap <= SIZE_MAX / 2, "buffer size");
        cap *= 2;
    }
    uint8_t *next = realloc(b->data, cap);
    require(next != NULL, "buffer allocation");
    b->data = next;
    b->cap = cap;
}

static void buffer_append(Buffer *b, const void *data, size_t len) {
    buffer_reserve(b, len);
    memcpy(b->data + b->len, data, len);
    b->len += len;
}

static void buffer_append_str(Buffer *b, const char *text) {
    buffer_append(b, text, strlen(text));
}

static void buffer_appendf(Buffer *b, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    va_list copy;
    va_copy(copy, args);
    int needed = vsnprintf(NULL, 0, fmt, copy);
    va_end(copy);
    require(needed >= 0, "format length");
    buffer_reserve(b, (size_t)needed + 1);
    int written = vsnprintf((char *)b->data + b->len, b->cap - b->len, fmt, args);
    va_end(args);
    require(written == needed, "format output");
    b->len += (size_t)written;
}

static void fixed_appendf(uint8_t *dst, size_t cap, size_t *used, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    int written = vsnprintf((char *)dst + *used, cap - *used, fmt, args);
    va_end(args);
    require(written >= 0 && *used + (size_t)written < cap, "fixed buffer overflow");
    *used += (size_t)written;
}

static size_t append_scalar(char *dst, size_t cap, size_t used, uint32_t scalar) {
    if (scalar < 0x80) {
        require(used + 1 < cap, "utf8 row");
        dst[used++] = (char)scalar;
    } else if (scalar < 0x800) {
        require(used + 2 < cap, "utf8 row");
        dst[used++] = (char)(0xC0 | (scalar >> 6));
        dst[used++] = (char)(0x80 | (scalar & 0x3F));
    } else if (scalar < 0x10000) {
        require(used + 3 < cap, "utf8 row");
        dst[used++] = (char)(0xE0 | (scalar >> 12));
        dst[used++] = (char)(0x80 | ((scalar >> 6) & 0x3F));
        dst[used++] = (char)(0x80 | (scalar & 0x3F));
    } else {
        require(used + 4 < cap, "utf8 row");
        dst[used++] = (char)(0xF0 | (scalar >> 18));
        dst[used++] = (char)(0x80 | ((scalar >> 12) & 0x3F));
        dst[used++] = (char)(0x80 | ((scalar >> 6) & 0x3F));
        dst[used++] = (char)(0x80 | (scalar & 0x3F));
    }
    return used;
}

static void extract_row(const ichor_IchorCell *cells, int row, char *out, size_t cap) {
    size_t used = 0;
    for (int x = 0; x < COLS; ++x) {
        const ichor_IchorCell *cell = &cells[row * COLS + x];
        if (cell->scalar == 0) continue;
        used = append_scalar(out, cap, used, cell->scalar);
        if (cell->mark != 0) used = append_scalar(out, cap, used, cell->mark);
    }
    while (used > 0 && out[used - 1] == ' ') --used;
    out[used] = '\0';
}

static void append_agent_line(Buffer *b, int line_no) {
    int variant = line_no % 5;
    int tool = line_no % (int)(sizeof tool_names / sizeof tool_names[0]);
    int note = line_no % (int)(sizeof mixed_notes / sizeof mixed_notes[0]);
    if (variant == 0) {
        buffer_appendf(b,
            "\x1b[32m[agent]\x1b[0m \x1b[36m%s\x1b[0m step=%04d "
            "src/session_%02d.rs:%03d | %s\r\n",
            tool_names[tool], line_no, line_no % 37, (line_no * 13) % 240,
            mixed_notes[note]);
    } else if (variant == 1) {
        buffer_appendf(b,
            "\x1b[31m- old value %04d\x1b[0m  \x1b[32m+ new value %04d\x1b[0m "
            "| 京都 строка %d\r\n",
            line_no, line_no + 1, line_no % 19);
    } else if (variant == 2) {
        buffer_appendf(b,
            "\x1b[33m│\x1b[0m ✓ [%03d/999] %s — время %d ms · %s\r\n",
            line_no % 1000, mixed_notes[note], 12 + line_no % 80,
            line_no % 2 ? "готово" : "в работе");
    } else if (variant == 3) {
        int percent = line_no % 101;
        buffer_appendf(b,
            "\r\x1b[2K\x1b[36mBuilding %04d\x1b[0m [%3d%%] "
            "src/module_%02d.blood | Сборка 京都\r\n",
            line_no, percent, line_no % 53);
    } else {
        buffer_appendf(b,
            "\x1b[1m● result\x1b[0m #%04d \x1b[34m%s\x1b[0m "
            "│ tests 42 passed │ файл %d │ ✓\r\n",
            line_no, tool_names[tool], line_no % 97);
    }
}

static void build_prefill(void) {
    int line = 0;
    while (line < PREFILL_LINES) {
        size_t before = prefill.len;
        append_agent_line(&prefill, line);
        // Keep prefill lines short enough to stay on one physical row.
        if (prefill.len - before > 112) {
            prefill.len = before;
            buffer_append_str(&prefill, "prefill log line | Сборка 京都 ✓\r\n");
        }
        ++line;
    }
}

static void build_chunks(void) {
    for (int c = 0; c < CHUNKS; ++c) {
        Buffer *b = &chunks[c];
        int line = c * 37 + 1;
        while (b->len < TARGET_CHUNK) {
            if (c % 8 == 3) {
                // In-place progress updates with carriage return and erase-line.
                for (int k = 0; k < 18; ++k) {
                    int percent = (k * 6 + c) % 101;
                    buffer_appendf(b,
                        "\r\x1b[2K\x1b[36mAgent progress\x1b[0m [%3d%%] "
                        "tool=edit_file | 京都 · Проверка %d\r\n",
                        percent, k);
                }
                buffer_appendf(b, "\x1b[32m✓ tool call complete\x1b[0m\r\n");
            } else if (c % 8 == 5) {
                // Small multi-row status repaint inside rows 1..30; return home.
                buffer_appendf(b,
                    "\x1b[29;1H\x1b[2K\x1b[1mAgent status\x1b[0m "
                    "│ thinking · строка %04d · 京都\r\n"
                    "\x1b[30;1H\x1b[2K\x1b[33mworking\x1b[0m "
                    "│ проверка сборки ✓ · step %04d\r\n",
                    line, line + c);
                line += 2;
            } else {
                append_agent_line(b, line++);
            }
        }
        buffer_append_str(b, "\x1b[30;1H");
    }
}

static void build_setup(void) {
    size_t used = 0;
    fixed_appendf(setup_bytes, sizeof setup_bytes, &used,
                  "\x1b[2J\x1b[H\x1b[1;%dr\x1b[%d;1H", SCROLL_ROWS, SCROLL_ROWS);
    setup_len = used;
}

static void final_line(int session, int row, char *dst, size_t cap) {
    char id[8];
    snprintf(id, sizeof id, "S%02d", session + 1);
    int n = 0;
    switch (row) {
        case 0:
            n = snprintf(dst, cap,
                "ICHOR MULTISESSION AGENT CLI SYNTHETIC REPORT  session=%s", id);
            break;
        case 1:
            n = snprintf(dst, cap,
                "model=synthetic-agent-cli-v1  workspace=/tmp/ichor-%s  renderer=none", id);
            break;
        case 2:
            n = snprintf(dst, cap,
                "✓ Сборка завершена · 京都 · café\xcc\x81 · ━━━━━━━━━━ 100%%");
            break;
        case 3:
            n = snprintf(dst, cap,
                "┌────────────────────────────────────────────────────────────────────┐");
            break;
        case 4:
            n = snprintf(dst, cap,
                "│ Tool calls: read_file(7) edit_file(4) run_tests(3) status=passed  │");
            break;
        case 29:
            n = snprintf(dst, cap,
                "Tests: 42 passed, 0 failed | Сборка 京都 ✓ | session=%s", id);
            break;
        case 30:
            n = snprintf(dst, cap,
                "status=complete session=%s probes=%04d final=ICHOR-MULTISESSION-%s-COMPLETE",
                id, PROBES, id);
            break;
        case 31:
            n = snprintf(dst, cap, "ICHOR-MULTISESSION-%s-COMPLETE", id);
            break;
        default:
            if (row >= 5 && row <= 12) {
                n = snprintf(dst, cap,
                    "│ [%02d] %-10s src/agent/step_%02d.rs:%03d | %s",
                    row - 4, tool_names[row % 6], row, row * 11,
                    mixed_notes[row % 5]);
            } else if (row >= 13 && row <= 20) {
                n = snprintf(dst, cap,
                    "│ %s line %03d: %s",
                    row % 2 ? "+" : "-", row * 7, mixed_notes[row % 5]);
            } else if (row >= 21 && row <= 28) {
                n = snprintf(dst, cap,
                    "│ [%-10s] build ok %3d%% | строка %02d | 京都 ✓",
                    tool_names[row % 6], (row - 20) * 12, row);
            } else {
                n = snprintf(dst, cap, "│ row %02d", row);
            }
            break;
    }
    require(n > 0 && (size_t)n < cap, "final line");
}

static void build_final_bytes(int session) {
    Session *s = &sessions[session];
    size_t used = 0;
    fixed_appendf(s->final_bytes, sizeof s->final_bytes, &used,
                  "\x1b[r\x1b[2J\x1b[H");
    for (int row = 0; row < ROWS; ++row) {
        final_line(session, row, s->expected_rows[row], sizeof s->expected_rows[row]);
        const char *prefix = "";
        const char *suffix = "";
        if (row == 0) { prefix = "\x1b[1;32m"; suffix = "\x1b[0m"; }
        else if (row == 2) { prefix = "\x1b[36m"; suffix = "\x1b[0m"; }
        else if (row == 30) { prefix = "\x1b[38;2;12;34;56m"; suffix = "\x1b[0m"; }
        else if (row == 31) { prefix = "\x1b[1m"; suffix = "\x1b[0m"; }
        fixed_appendf(s->final_bytes, sizeof s->final_bytes, &used,
                      "%s%s%s%s", prefix, s->expected_rows[row], suffix,
                      row + 1 < ROWS ? "\r\n" : "");
    }
    fixed_appendf(s->final_bytes, sizeof s->final_bytes, &used,
                  "\x1b[?25h\x1b[25;24H");
    s->final_len = used;
}

static void probe_lines(int session, int probe, char *line0, size_t cap0,
                        char *line1, size_t cap1) {
    int width = 20;
    int filled = (probe * width + PROBES - 1) / PROBES;
    char bar[32];
    if (filled > width) filled = width;
    for (int i = 0; i < width; ++i) bar[i] = i < filled ? '#' : '-';
    bar[width] = '\0';
    int n0 = snprintf(line0, cap0,
        "Agent S%02d | probe %04d/%04d | compiling 京都 · Проверка",
        session + 1, probe, PROBES);
    int n1 = snprintf(line1, cap1,
        "[%s] tool=edit files=%02d | Сборка 京都 ✓", bar, probe % 100);
    require(n0 > 0 && (size_t)n0 < cap0 && n1 > 0 && (size_t)n1 < cap1,
            "probe line");
}

static void write_all(int fd, const uint8_t *data, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, data + off, len - off);
        if (n > 0) {
            off += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            fail("PTY write");
        }
    }
}

static void *producer(void *arg) {
    Session *s = arg;
    pthread_mutex_lock(&gate_mutex);
    ++gate_ready_count;
    pthread_cond_signal(&gate_ready);
    while (!gate_open) pthread_cond_wait(&gate_go, &gate_mutex);
    pthread_mutex_unlock(&gate_mutex);
    size_t written = 0;
    write_all(s->slave_fd, setup_bytes, setup_len);
    written += setup_len;
    int probe_no = 1;
    for (int pass = 0; pass < PASSES; ++pass) {
        for (int c = 0; c < CHUNKS; ++c) {
            Buffer *chunk = &chunks[c];
            write_all(s->slave_fd, chunk->data, chunk->len);
            written += chunk->len;

            char line0[160], line1[160];
            probe_lines(s->index, probe_no, line0, sizeof line0, line1, sizeof line1);
            Buffer update = {0};
            buffer_appendf(&update,
                "\x1b[31;1H\x1b[2K%s\x1b[32;1H\x1b[2K%s\x1b[30;1H",
                line0, line1);
            atomic_store_explicit(&s->probe_ns[probe_no], now_ns(), memory_order_release);
            write_all(s->slave_fd, update.data, update.len);
            written += update.len;
            free(update.data);
            ++probe_no;
        }
    }
    while (!atomic_load_explicit(&s->final_ack, memory_order_acquire)) {
        struct timespec pause = {.tv_sec = 0, .tv_nsec = 100000};
        nanosleep(&pause, NULL);
    }
    write_all(s->slave_fd, s->final_bytes, s->final_len);
    written += s->final_len;
    atomic_store_explicit(&s->written, written, memory_order_relaxed);
    atomic_store_explicit(&s->done, true, memory_order_release);
    return NULL;
}

static int compare_double(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static int rank_index(int n, int percent) {
    int index = (n * percent + 99) / 100 - 1;
    if (index < 0) index = 0;
    if (index >= n) index = n - 1;
    return index;
}

static Summary summarize(const double *values, int n) {
    require(n > 0, "empty summary");
    double *copy = malloc((size_t)n * sizeof *copy);
    require(copy != NULL, "summary allocation");
    memcpy(copy, values, (size_t)n * sizeof *copy);
    qsort(copy, (size_t)n, sizeof *copy, compare_double);
    Summary s = {
        .p50 = copy[rank_index(n, 50)],
        .p95 = copy[rank_index(n, 95)],
        .p99 = copy[rank_index(n, 99)],
        .max = copy[rank_index(n, 100)],
    };
    free(copy);
    return s;
}

static void parse_probe_number(Session *s, int *probe_out) {
    // Fixed prefix: "Agent S01 | probe " is 18 columns; digits occupy 18..21.
    if (COLS <= 21) return;
    int value = 0;
    for (int x = 18; x < 22; ++x) {
        uint32_t scalar = s->cells[30 * COLS + x].scalar;
        if (scalar < '0' || scalar > '9') return;
        value = value * 10 + (int)(scalar - '0');
    }
    if (value <= s->observed_probe || value > PROBES) return;
    char line0[160], line1[160], got0[1024], got1[1024];
    probe_lines(s->index, value, line0, sizeof line0, line1, sizeof line1);
    extract_row(s->cells, 30, got0, sizeof got0);
    extract_row(s->cells, 31, got1, sizeof got1);
    if (strcmp(got0, line0) != 0 || strcmp(got1, line1) != 0) return;
    // A probe write can be split across reads; one footer row may have been
    // dirtied by the previous chunk and the other by this chunk.
    if (!s->dirty[30] && !s->dirty[31]) return;
    *probe_out = value;
}

static void record_observed_probes(Session *s, int observed) {
    uint64_t verified_at = now_ns();
    for (int p = s->observed_probe + 1; p <= observed; ++p) {
        uint64_t sent = atomic_load_explicit(&s->probe_ns[p], memory_order_acquire);
        require(sent != 0 && verified_at >= sent, "probe timestamp order");
        require(s->latency_count < PROBES, "probe count");
        s->latency_ms[s->latency_count++] = (double)(verified_at - sent) / 1e6;
    }
    s->observed_probe = observed;
    if (observed == PROBES) {
        atomic_store_explicit(&s->final_ack, true, memory_order_release);
    }
}

static void finalize_session(Session *s, uint64_t *finish_ns) {
    require(ichor_finish(s->handle) != 0, "ichor_finish");
    uint64_t revision = ichor_snapshot(s->handle, 0, &s->view, s->cells,
                                       COLS * ROWS, s->dirty, ROWS);
    *finish_ns = now_ns();
    if (revision == 0) {
        snprintf(s->error, sizeof s->error, "full_snapshot_failed");
        return;
    }
    if (s->view.cols != COLS || s->view.rows != ROWS ||
        s->view.cursor_x != 23 || s->view.cursor_y != 24 ||
        !s->view.cursor_visible || s->view.alternate ||
        s->view.history_rows != HISTORY) {
        snprintf(s->error, sizeof s->error, "final_metadata_mismatch");
        return;
    }
    for (int row = 0; row < ROWS; ++row) {
        char got[1024];
        extract_row(s->cells, row, got, sizeof got);
        if (strcmp(got, s->expected_rows[row]) != 0) {
            snprintf(s->error, sizeof s->error, "final_row_%02d_mismatch", row);
            return;
        }
    }
    const ichor_IchorCell *title = &s->cells[0];
    const ichor_IchorCell *check = &s->cells[2 * COLS];
    const ichor_IchorCell *status = &s->cells[30 * COLS];
    const ichor_IchorCell *token = &s->cells[31 * COLS];
    if (title->scalar != 'I' || title->fg != 0x01000002 || !(title->flags & 1) ||
        check->scalar != 0x2713 || check->fg != 0x01000006 || check->flags != 0 ||
        status->scalar != 's' || status->fg != 0x020c2238 ||
        token->scalar != 'I' || !(token->flags & 1)) {
        snprintf(s->error, sizeof s->error, "final_style_mismatch");
        return;
    }
    if (s->latency_count != PROBES || s->observed_probe != PROBES) {
        snprintf(s->error, sizeof s->error, "probes_%d_of_%d",
                 s->latency_count, PROBES);
        return;
    }
    s->verified = true;
}

static void print_summary_fields(const Summary *s) {
    printf("{\"p50\":%.4f,\"p95\":%.4f,\"p99\":%.4f,\"max\":%.4f}",
           s->p50, s->p95, s->p99, s->max);
}

static void cleanup(void) {
    for (int i = 0; i < session_count; ++i) {
        Session *s = &sessions[i];
        if (s->handle) {
            ichor_destroy(s->handle);
            s->handle = 0;
        }
        if (s->slave_fd >= 0) close(s->slave_fd);
        if (s->master_fd >= 0) close(s->master_fd);
    }
    blood_thread_leave();
}

int main(int argc, char **argv) {
    if (argc < 2 || argc > 4) {
        fprintf(stderr, "Usage: multisession 1..%d [--timeout SECONDS]\n", MAX_SESSIONS);
        return 2;
    }
    session_count = atoi(argv[1]);
    if (session_count < 1 || session_count > MAX_SESSIONS) {
        fprintf(stderr, "multisession: session count must be 1..%d\n", MAX_SESSIONS);
        return 2;
    }
    double timeout_s = 60.0;
    for (int i = 2; i < argc; ++i) {
        if (!strcmp(argv[i], "--timeout") && i + 1 < argc) {
            timeout_s = atof(argv[++i]);
        } else {
            fprintf(stderr, "multisession: unknown argument %s\n", argv[i]);
            return 2;
        }
    }
    if (!(timeout_s > 0.0 && timeout_s <= 300.0)) {
        fprintf(stderr, "multisession: timeout must be in (0, 300]\n");
        return 2;
    }

    require(blood_thread_enter() == 0, "thread registration");

    build_prefill();
    build_chunks();
    build_setup();

    for (int i = 0; i < session_count; ++i) {
        Session *s = &sessions[i];
        s->index = i;
        s->master_fd = -1;
        s->slave_fd = -1;
        s->observed_probe = 0;
        s->latency_count = 0;
        atomic_init(&s->written, 0);
        atomic_init(&s->done, false);
        atomic_init(&s->final_ack, false);
        for (int p = 0; p <= PROBES; ++p) atomic_init(&s->probe_ns[p], 0);
        build_final_bytes(i);

        struct winsize window = {.ws_col = COLS, .ws_row = ROWS};
        require(openpty(&s->master_fd, &s->slave_fd, NULL, NULL, &window) == 0,
                "openpty");
        struct termios mode;
        require(tcgetattr(s->slave_fd, &mode) == 0, "read tty mode");
        cfmakeraw(&mode);
        require(tcsetattr(s->slave_fd, TCSANOW, &mode) == 0, "raw mode");
        int flags = fcntl(s->master_fd, F_GETFL, 0);
        require(flags >= 0 && fcntl(s->master_fd, F_SETFL, flags | O_NONBLOCK) == 0,
                "nonblocking master");

        s->handle = ichor_create(COLS, ROWS, HISTORY);
        require(s->handle != 0, "ichor_create");
        for (size_t off = 0; off < prefill.len; off += 16384) {
            size_t len = prefill.len - off;
            if (len > 16384) len = 16384;
            require(ichor_feed(s->handle, prefill.data + off, len) != 0, "prefill feed");
        }
        s->revision = ichor_snapshot(s->handle, 0, &s->view, s->cells,
                                     COLS * ROWS, s->dirty, ROWS);
        require(s->revision != 0 && s->view.history_rows == HISTORY, "prefill snapshot");
    }
    free(prefill.data);
    prefill = (Buffer){0};
    long prefill_rss = peak_rss_bytes();

    struct rusage before_cpu, after_cpu;
    for (int i = 0; i < session_count; ++i) {
        require(pthread_create(&sessions[i].thread, NULL, producer, &sessions[i]) == 0,
                "producer thread");
    }
    pthread_mutex_lock(&gate_mutex);
    while (gate_ready_count < session_count) pthread_cond_wait(&gate_ready, &gate_mutex);
    require(getrusage(RUSAGE_SELF, &before_cpu) == 0, "getrusage before");
    uint64_t start_ns = now_ns();
    gate_open = true;
    pthread_cond_broadcast(&gate_go);
    pthread_mutex_unlock(&gate_mutex);

    struct pollfd fds[MAX_SESSIONS];
    bool active[MAX_SESSIONS];
    for (int i = 0; i < session_count; ++i) {
        fds[i] = (struct pollfd){.fd = sessions[i].master_fd, .events = POLLIN};
        active[i] = true;
    }
    int remaining = session_count;
    uint64_t deadline = start_ns + (uint64_t)(timeout_s * 1e9);
    int cursor = 0;
    uint8_t buffer[READ_CHUNK];

    while (remaining > 0) {
        if (now_ns() > deadline) {
            fprintf(stderr, "multisession: timed out with %d active sessions\n", remaining);
            for (int i = 0; i < session_count; ++i) {
                if (!active[i]) continue;
                Session *s = &sessions[i];
                fprintf(stderr,
                        "  session %d: received=%zu written=%zu done=%d ack=%d observed=%d latency=%d\n",
                        i + 1, s->received,
                        atomic_load_explicit(&s->written, memory_order_relaxed),
                        (int)atomic_load_explicit(&s->done, memory_order_acquire),
                        (int)atomic_load_explicit(&s->final_ack, memory_order_acquire),
                        s->observed_probe, s->latency_count);
            }
            return 1;
        }
        int ready = poll(fds, (nfds_t)session_count, 1);
        if (ready < 0 && errno == EINTR) continue;
        require(ready >= 0, "poll");
        for (int step = 0; step < session_count; ++step) {
            int i = (cursor + step) % session_count;
            if (!active[i]) continue;
            Session *s = &sessions[i];
            if (fds[i].revents & (POLLIN | POLLHUP | POLLERR)) {
                ssize_t n = read(s->master_fd, buffer, sizeof buffer);
                if (n > 0) {
                    s->received += (size_t)n;
                    require(ichor_feed(s->handle, buffer, (size_t)n) != 0, "ichor_feed");
                    s->revision = ichor_snapshot(s->handle, s->revision, &s->view,
                                                 s->cells, COLS * ROWS, s->dirty, ROWS);
                    require(s->revision != 0, "incremental snapshot");
                    int observed = s->observed_probe;
                    parse_probe_number(s, &observed);
                    if (observed > s->observed_probe) record_observed_probes(s, observed);
                } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
                    // No more bytes currently buffered on this PTY.
                } else if (n == 0) {
                    // EOF is handled below only after producer_done and byte equality.
                } else {
                    fail("PTY read");
                }
            }
            if (atomic_load_explicit(&s->done, memory_order_acquire) &&
                s->received == atomic_load_explicit(&s->written, memory_order_relaxed)) {
                uint64_t finish_ns = 0;
                finalize_session(s, &finish_ns);
                s->active_s = (double)(finish_ns - start_ns) / 1e9;
                active[i] = false;
                fds[i].fd = -1;
                --remaining;
            }
        }
        cursor = (cursor + 1) % session_count;
    }
    uint64_t end_ns = now_ns();
    require(getrusage(RUSAGE_SELF, &after_cpu) == 0, "getrusage after");
    for (int i = 0; i < session_count; ++i) {
        require(pthread_join(sessions[i].thread, NULL) == 0, "producer join");
    }
    long peak_rss = peak_rss_bytes();

    double elapsed_s = (double)(end_ns - start_ns) / 1e9;
    double user_ms = ((double)(after_cpu.ru_utime.tv_sec - before_cpu.ru_utime.tv_sec) +
                      (double)(after_cpu.ru_utime.tv_usec - before_cpu.ru_utime.tv_usec) / 1e6) * 1000.0;
    double system_ms = ((double)(after_cpu.ru_stime.tv_sec - before_cpu.ru_stime.tv_sec) +
                        (double)(after_cpu.ru_stime.tv_usec - before_cpu.ru_stime.tv_usec) / 1e6) * 1000.0;
    double cpu_ms = user_ms + system_ms;

    double *all_latencies = malloc((size_t)session_count * PROBES * sizeof *all_latencies);
    require(all_latencies != NULL, "latency allocation");
    int all_count = 0;
    unsigned long long total_bytes = 0;
    bool ok = true;
    for (int i = 0; i < session_count; ++i) {
        Session *s = &sessions[i];
        if (!s->verified) ok = false;
        total_bytes += (unsigned long long)s->received;
        for (int k = 0; k < s->latency_count; ++k) {
            all_latencies[all_count++] = s->latency_ms[k];
        }
    }
    Summary all_summary = summarize(all_latencies, all_count);

    printf("{\"version\":1,\"ok\":%s,\"sessions\":%d,"
           "\"geometry\":{\"cols\":%d,\"rows\":%d,\"history\":%d},"
           "\"workload\":{\"chunks\":%d,\"passes\":%d,\"probes_per_session\":%d},"
           "\"elapsed_s\":%.6f,\"bytes\":%llu,\"throughput_MB_s\":%.3f,"
           "\"process\":{\"cpu_ms\":%.3f,\"user_ms\":%.3f,\"system_ms\":%.3f,"
           "\"cpu_percent\":%.2f,\"prefill_peak_rss_bytes\":%ld,"
           "\"peak_rss_bytes\":%ld},"
           "\"latency_ms\":",
           ok ? "true" : "false", session_count, COLS, ROWS, HISTORY,
           CHUNKS, PASSES, PROBES, elapsed_s, total_bytes,
           (double)total_bytes / elapsed_s / 1e6,
           cpu_ms, user_ms, system_ms, cpu_ms / (elapsed_s * 1000.0) * 100.0,
           prefill_rss, peak_rss);
    print_summary_fields(&all_summary);
    printf(",\"session_results\":[");
    for (int i = 0; i < session_count; ++i) {
        Session *s = &sessions[i];
        Summary ss = summarize(s->latency_ms, s->latency_count > 0 ? s->latency_count : 1);
        printf("%s{\"session\":%d,\"verified\":%s,\"bytes\":%llu,"
               "\"throughput_MB_s\":%.3f,\"probes_verified\":%d,"
               "\"latency_ms\":",
               i ? "," : "", i + 1, s->verified ? "true" : "false",
               (unsigned long long)s->received,
               s->active_s > 0 ? (double)s->received / s->active_s / 1e6 : 0.0,
               s->latency_count);
        print_summary_fields(&ss);
        printf(",\"error\":\"%s\"}", s->error);
    }
    printf("]}\n");
    free(all_latencies);
    cleanup();
    return ok ? 0 : 1;
}
