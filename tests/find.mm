// Build with clang++ -std=c++17 -O2 -fobjc-arc -Imacos -Ibuild tests/find.mm
//   build/libichor.a -framework Foundation -o /tmp/ichor-find
#include "Find.hpp"
#include <cassert>
#include <cstdio>
#include <cstring>

int main() {
    @autoreleasepool {
        assert(blood_thread_enter() == 0);
        ichor::Viewport p;
        p.handle = ichor_create(8, 3, 8);
        assert(p.handle && p.sync(8, 3));
        auto feed = [&](const char *s) {
            assert(ichor_feed(p.handle, (const uint8_t *)s, strlen(s)));
            assert(p.sync(p.cols, p.rows));
        };
        ichor::Find f;
        auto search = [&](NSString *query, bool exact = false) {
            f.begin(p, query, exact);
            while (!f.scan(p, 1)) {}
            f.choose(p, 0, true);
            return f.hits.size();
        };
        feed("1234567中Я\r\nПрИвЕт\r\nfoo\r\nbar\r\n👩🏽‍💻é\r\nпривет");
        p.begin(0, 0, 2, false);
        assert(p.text() == U"bar");
        assert(search(@"7中я") == 1);
        assert(f.hits[0].start == 6 && f.hits[0].end == 11 && p.offset == 4);
        assert(p.text() == U"bar");
        f.restore(p);
        assert(!p.offset && p.text() == U"bar");
        assert(!search(@"7 中") && !search(@"foobar") && !search(@"foo\nbar"));
        assert(!search(@"👩") && search(@"👩🏽‍💻É") == 1);
        assert(f.hits[0].end - f.hits[0].start == 3);
        assert(search(@"привет", true) == 1 && search(@"привет") == 2);
        assert(f.current == 1 && !p.offset);
        f.choose(p, 1, true);
        assert(!f.current && p.offset && p.text() == U"bar");
        f.choose(p, -1, true);
        assert(f.current == 1 && !p.offset);
        assert(!search(@"") && !f.active());

        p.scroll(2);
        const auto before = p.top();
        assert(search(@"7中") == 1);
        feed("\r\nmore");
        f.changed(p);
        assert(f.scan(p, 64) && f.hits.size() == 1);
        f.restore(p);
        assert(p.top() == before);
        feed("\r\n1\r\n2\r\n3\r\n4");
        f.changed(p);
        assert(f.scan(p, 64) && f.hits.empty() && p.text() == U"bar");
        feed("\033[?1049hStraße");
        assert(!f.compatible(p) && !p.offset);
        f.changed(p);
        assert(f.scan(p, 64) && f.hits.empty());
        assert(search(@"STRASSE") == 1 && f.hits[0].end - f.hits[0].start == 6);
        feed("\r\033[2Kchanged");
        f.changed(p);
        assert(f.scan(p, 64) && f.hits.empty());
        feed("\033[?1049l");
        assert(search(@"привет") == 2);
        assert(ichor_resize(p.handle, 4, 3) && p.sync(4, 3) && !f.compatible(p));
        f.changed(p);
        assert(f.scan(p, 64) && !f.hits.empty());
        assert(ichor_destroy(p.handle));
        // Evict a row that cuts through the first "aaa". A previously
        // skipped start becomes the first match in the retained suffix.
        p = {};
        p.handle = ichor_create(4, 2, 1);
        assert(p.handle && p.sync(4, 2));
        feed("xxaaaaaabbbb");
        assert(search(@"aaa") == 2 && f.hits[0].start == 2);
        feed("\r\nnext");
        f.changed(p);
        assert(f.scan(p, 64) && f.hits.size() == 1 && f.hits[0].start == 4);
        assert(ichor_destroy(p.handle));
        // Exercise dense endpoint blocks on both sides of line zero.
        ichor::FindHits dense;
        for (int n = -140; n < 190; n += 2) dense.add(n, n + 2);
        dense.keep(8, 150);
        for (size_t n = 0; n < dense.size(); ++n) {
            const auto hit = dense[n];
            assert(hit.start == int64_t(n) * 2 - 124 && hit.end == hit.start + 2);
            assert(dense.starts.before(hit.start) == n && dense.ends.before(hit.end) == n + 1);
        }
        p = {};
        p.handle = ichor_create(32, 2, 0);
        assert(p.handle && p.sync(32, 2));
        feed("a\033[8msecret\033[0mb \033[31;41mprivate\033[0m visible");
        assert(!search(@"secret") && !search(@"ab") && !search(@"private") && search(@"visible") == 1);
        assert(ichor_destroy(p.handle));
        blood_thread_leave();
        puts("PASS: Unicode, case, wrap extent, navigation, selection, ring, live edits, alternate, reflow");
    }
}
