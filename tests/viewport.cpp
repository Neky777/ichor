#include "Viewport.hpp"
#include "InputQueue.hpp"
#include <fcntl.h>
#include <sys/socket.h>
#include <cassert>
#include <cstdio>
#include <cstring>

static void test_pressure() {
    int pair[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    assert(fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0);
    assert(fcntl(pair[1], F_SETFL, O_NONBLOCK) == 0);
    ichor::InputQueue q;
    std::string payload(4u << 20, 'a');
    for (size_t i = 0; i < payload.size(); i += 37) payload[i] = char(i);
    assert(q.append(payload.data(), payload.size()));
    assert(!q.append("!", 1));
    assert(q.flush(pair[0]) && q.pending() && q.pending() < payload.size());
    assert(q.append("end", 3));
    payload += "end";
    size_t seen = 0;
    char buf[7919];
    for (unsigned step = 0; step < 5000 && seen < payload.size(); ++step) {
        assert(q.flush(pair[0]));
        ssize_t n = read(pair[1], buf, sizeof buf);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        assert(n > 0 && payload.compare(seen, n, buf, n) == 0);
        seen += n;
    }
    assert(!q.pending() && seen == payload.size());
    close(pair[0]);
    close(pair[1]);
}

int main() {
    test_pressure();
    assert(blood_thread_enter() == 0);
    ichor::Viewport p;
    p.handle = ichor_create(12, 3, 3);
    assert(p.handle && p.sync(12,3));
    auto write = [&](const char *data) {
        assert(ichor_feed(p.handle, (const uint8_t *)data, strlen(data)));
        assert(p.sync(12,3));
    };
    write("one\r\n中👩🏽‍💻ạ́\r\nthree\r\nfour\r\nfive");
    assert(p.state.history_rows == 2 && p.offset == 0);
    p.scroll(2);
    p.begin(1, 1, 1, false); // trailing half of a wide character
    p.begin(4, 1, 1, true);
    assert(p.text() == U"中👩🏽‍💻ạ́");
    write("\r\nsix");
    assert(p.offset == 3 && p.text() == U"中👩🏽‍💻ạ́");
    write("\r\nseven");
    assert(p.offset == 3 && p.text() == U"中👩🏽‍💻ạ́");
    write("\r\neight");
    assert(p.offset == 3 && !p.selecting); // expired selection cannot alias a new row
    p.begin(3, 0, 2, false);
    assert(p.text() == U"three");
    p.begin(4, 1, 3, false);
    assert(p.text() == U"four");
    p.scroll(-1);
    p.begin(1, 2, 1, false);
    p.begin(0, 0, 1, true);
    assert(p.text() == U"four\nfive\nsi");
    p.all();
    assert(p.text() == U"three\nfour\nfive\nsix\nseven\neight");
    write("\033[?1h\033[?2004h\033[?1049hnew");
    assert(p.state.application_cursor && p.state.bracketed_paste && p.state.alternate);
    assert(!p.offset && !p.selecting && p.state.history_rows == 0);
    write("\033[?1049l\033[?2004l\033[?1l");
    assert(!p.state.application_cursor && !p.state.bracketed_paste && !p.state.alternate);
    p.scroll(2);
    write("\033[3J");
    assert(!p.offset);
    ichor_IchorCell buf[12];
    assert(!ichor_read_row(p.handle, 0, buf, 11));
    assert(!ichor_read_row(p.handle, 3, buf, 12));
    assert(ichor_read_row(p.handle, 0, buf, 12) && buf[0].scalar == 's');
    assert(ichor_destroy(p.handle) && !p.sync(12,3));
    p = ichor::Viewport{};
    p.handle = ichor_create(12, 3, 8);
    assert(p.handle && p.sync(12, 3));
    write("src/worker/long-path.rs\r\nnext");
    p.begin(2, 1, 2, false);
    assert(p.text() == U"src/worker/long-path.rs");
    p.begin(1, 0, 2, false);
    assert(p.text() == U"src/worker/long-path.rs");
    write("\r\nabc12345678中\r\nexactly 12  cols");
    p.all();
    assert(p.text() == U"src/worker/long-path.rs\nnext\nabc12345678中\nexactly 12  cols");
    p.begin(0, 0, 3, false);
    assert(p.text() == U"abc12345678中");
    assert(ichor_resize(p.handle, 6, 3) && p.sync(6, 3));
    p.all();
    assert(p.text() == U"src/worker/long-path.rs\nnext\nabc12345678中\nexactly 12  cols");
    assert(ichor_destroy(p.handle));
    p = ichor::Viewport{};
    p.handle = ichor_create(12, 3, 8);
    assert(p.handle && p.sync(12, 3));
    write("one\r\ntwo\r\nthree\r\nfour\r\nfive");
    p.scroll(1);
    p.begin(1, 0, 2, false);
    auto line = p.top();
    assert(p.text() == U"two");
    assert(ichor_resize(p.handle, 12, 2) && p.sync(12, 2));
    assert(p.top() == line && p.text() == U"two" && p.offset == 2);
    assert(ichor_resize(p.handle, 12, 5) && p.sync(12, 5));
    assert(p.top() == line && p.text() == U"two");
    assert(ichor_resize(p.handle, 10, 5) && p.sync(10, 5));
    assert(!p.offset && !p.selecting);
    assert(ichor_destroy(p.handle));
    blood_thread_leave();
    puts("PASS: selection, cluster extraction, scroll anchoring, input modes and backpressure");
}
