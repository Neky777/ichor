#pragma once
#import <Foundation/Foundation.h>
#include "Viewport.hpp"
#include <deque>
#include <optional>

namespace ichor {

// Half-open absolute cell coordinates survive both scrolling and ring rotation.
// The Metal selection, including its direction and drag anchor, is independent.
struct FindHit {
    int64_t start, end;
};

// One bit per endpoint in each occupied 64-cell block. A one-character
// query in dense output must not allocate two integers per terminal cell.
// Ranks allow direct navigation even after evicting the front of the ring.
class FindMarks {
    struct Block {
        int64_t base;
        size_t rank;
        uint64_t bits;
    };
    std::deque<Block> blocks;
    size_t first = 0, tail = 0;
    const Block &block(size_t rank) const {
        return *std::prev(std::upper_bound(blocks.begin(), blocks.end(), rank,
            [](size_t i, const Block &b) { return i < b.rank; }));
    }
public:
    size_t size() const { return tail - first; }
    void append(int64_t pos) {
        const auto base = pos & ~int64_t(63);
        if (blocks.empty() || blocks.back().base != base) blocks.push_back({base, tail, 0});
        blocks.back().bits |= uint64_t(1) << (pos - base);
        ++tail;
    }
    int64_t at(size_t index) const {
        const auto &b = block(first + index);
        auto bits = b.bits;
        for (size_t n = first + index - b.rank; n; --n) bits &= bits - 1;
        return b.base + __builtin_ctzll(bits);
    }
    size_t before(int64_t pos) const {
        auto it = std::lower_bound(blocks.begin(), blocks.end(), pos & ~int64_t(63),
            [](const Block &b, int64_t base) { return b.base < base; });
        if (it == blocks.end()) return size();
        const auto below = pos <= it->base ? 0 : (uint64_t(1) << (pos - it->base)) - 1;
        return it->rank - first + __builtin_popcountll(it->bits & below);
    }
    void keep(size_t start, size_t end) {
        if (start >= end) { blocks.clear(); first = tail = 0; return; }
        if (end < size()) {
            const auto last = at(end - 1);
            while (blocks.back().base > last) blocks.pop_back();
            blocks.back().bits &= UINT64_MAX >> (63 - (last - blocks.back().base));
            tail = first + end;
        }
        if (start) {
            const auto begin = at(start);
            while (blocks.front().base + 64 <= begin) blocks.pop_front();
            blocks.front().bits &= UINT64_MAX << (begin - blocks.front().base);
            first += start;
            blocks.front().rank = first;
        }
    }
};

struct FindHits {
    FindMarks starts, ends;
    size_t size() const { return starts.size(); }
    bool empty() const { return !size(); }
    FindHit operator[](size_t i) const { return {starts.at(i), ends.at(i) + 1}; }
    void add(int64_t start, int64_t end) { starts.append(start); ends.append(end - 1); }
    void keep(size_t start, size_t end) { starts.keep(start, end); ends.keep(start, end); }
};

struct Find {
    FindHits hits;
    size_t current = 0;
    std::optional<int64_t> cursor;

    void begin(const Viewport &p, NSString *text, bool exact) {
        sensitive = exact;
        singles.fill({});
        NSString *normalized = fold(text);
        needle.resize(normalized.length);
        if (!needle.empty()) [normalized getCharacters:needle.data() range:NSMakeRange(0, needle.size())];
        // KMP needs just one query's worth of cell origins, even for a log
        // with no hard breaks. A continuation column never emits a character.
        origins.resize(needle.size());
        prefix.assign(needle.size(), 0);
        for (size_t i = 1, j = 0; i < needle.size(); ++i) {
            while (j && needle[i] != needle[j]) j = prefix[j - 1];
            if (needle[i] == needle[j]) ++j;
            prefix[i] = j;
        }
        reset(p);
    }

    bool active() const { return !needle.empty(); }
    bool compatible(const Viewport &p) const {
        return generation == p.state.generation && cols == p.cols && rows == p.rows;
    }

    // A feed can edit the old live screen, but earlier history stays
    // immutable. Resume from the saved partial match at that boundary,
    // even for a single soft-wrapped line spanning the entire ring.
    void changed(const Viewport &p) {
        if (!compatible(p)) { reset(p); return; }
        const auto start = hits.starts.before(p.first() * cols);
        // Clipping through a non-overlapping match can change which
        // occurrences survive (e.g. "aaa" inside a long run of 'a').
        if (next < p.first() || live > int64_t(p.state.archived) || start != hits.ends.before(p.first() * cols)) {
            restart(p);
            return;
        }
        const auto end = hits.ends.before(live * cols);
        hits.keep(start, end);
        if (next > live) {
            next = std::max(live, p.first());
            matched = 0;
            if (next > p.first() && !boundary.empty() && ichor_soft_wrapped(p.handle, p.ordinal(next))) {
                std::copy(boundary.begin(), boundary.end(), origins.begin());
                matched = head = boundary.size();
            }
        }
        while (matched && origins[(head + needle.size() - matched) % needle.size()] < p.first() * cols)
            matched = prefix[matched - 1];
        live = int64_t(p.state.archived);
    }

    // Read only on the handle's owning thread. The caller can yield between
    // batches, or discard the entire scan immediately on another edit.
    bool scan(const Viewport &p, unsigned limit) {
        if (!active()) return true;
        const auto bottom = int64_t(p.state.archived) + rows;
        for (; next < bottom && limit; ++next, --limit) {
            if (next == live) {
                boundary.clear();
                for (size_t i = 0; i < matched; ++i)
                    boundary.push_back(origins[(head + needle.size() - matched + i) % needle.size()]);
            }
            const auto row = p.ordinal(next);
            const auto written = ichor_resume_columns(p.handle, row, 0);
            if (!written || !ichor_read_row(p.handle, row, cells.data(), cols)) {
                matched = 0;
                continue;
            }
            const auto wrap = ichor_wrap_columns(p.handle, row, 0);
            const auto end = std::min(cols, (wrap ? wrap : written) - 1);
            for (uint32_t x = 0; x < end; ++x) {
                const auto &cell = cells[x];
                if (!cell.scalar) continue;
                // Match the holder's concealment rules. Do not reveal a
                // hidden value through counts or join its two neighbours.
                if ((cell.flags & 64) || (cell.fg && cell.fg == cell.bg)) {
                    matched = 0;
                    continue;
                }
                const auto pos = next * cols + x;
                const int width = 1 + (x + 1 < cols && !cells[x + 1].scalar);
                if (!cell.mark && cell.scalar < 128) {
                    auto c = cell.scalar;
                    if (!sensitive && c >= 'A' && c <= 'Z') c += 'a' - 'A';
                    accept(c, pos, pos + width, true, true);
                } else if (!cell.mark && singles[cell.scalar % singles.size()].scalar == cell.scalar) {
                    accept(singles[cell.scalar % singles.size()].unit, pos, pos + width, true, true);
                } else {
                    @autoreleasepool {
                        uint32_t seq[16];
                        auto n = cluster(p.handle, row, x, cell, seq);
                        NSString *s = fold([[NSString alloc] initWithBytes:seq length:4 * n
                                                                 encoding:NSUTF32LittleEndianStringEncoding]);
                        if (!cell.mark && s.length == 1)
                            singles[cell.scalar % singles.size()] = {cell.scalar, [s characterAtIndex:0]};
                        for (NSUInteger i = 0; i < s.length; ++i)
                            accept([s characterAtIndex:i], pos, pos + width, i == 0, i + 1 == s.length);
                    }
                }
            }
            if (!wrap) matched = 0;
        }
        return next == bottom;
    }

    // Start near the reader, and keep the same occurrence across a refresh.
    // Explicit movement wraps in either direction.
    void choose(Viewport &p, int steps, bool reveal) {
        if (hits.empty()) { current = 0; return; }
        const auto target = cursor.value_or(p.top() * cols);
        int64_t index = hits.starts.before(target), count = hits.size();
        if (index == count && !steps) index = count - 1;
        if (steps > 0 && (!cursor || index == count || hits[index].start != target)) --steps;
        current = size_t(((index + steps) % count + count) % count);
        auto hit = hits[current];
        cursor = hit.start;
        if (reveal) {
            const auto a = p.first() + (hit.start - p.first() * cols) / cols;
            const auto b = p.first() + (hit.end - 1 - p.first() * cols) / cols;
            p.reveal(a, b);
        }
    }

    void restore(Viewport &p) const {
        if (compatible(p)) p.scrollTo(original.value_or(int64_t(p.state.archived)));
    }

private:
    uint64_t generation = 0;
    uint32_t cols = 0, rows = 0;
    int64_t live = 0, next = 0;
    std::optional<int64_t> original;
    bool sensitive = false;
    std::vector<ichor_IchorCell> cells;
    std::vector<unichar> needle;
    std::vector<size_t> prefix;
    std::vector<int64_t> origins, boundary;
    struct Single { uint32_t scalar; unichar unit; };
    std::array<Single, 256> singles = {};
    size_t matched = 0, head = 0;

    void restart(const Viewport &p) {
        hits.keep(0, 0);
        boundary.clear();
        current = matched = head = 0;
        next = p.first();
        live = int64_t(p.state.archived);
    }
    void reset(const Viewport &p) {
        restart(p);
        cursor.reset();
        original = p.offset ? std::optional<int64_t>(p.top()) : std::nullopt;
        generation = p.state.generation;
        cols = p.cols;
        rows = p.rows;
        cells.resize(cols);
    }
    NSString *fold(NSString *s) const {
        if (!sensitive) s = [s stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil];
        return s.precomposedStringWithCanonicalMapping;
    }
    void accept(unichar c, int64_t start, int64_t end, bool first, bool last) {
        // Never split a composed glyph or half of a case expansion.
        origins[head] = first ? start : INT64_MIN;
        if (++head == origins.size()) head = 0;
        while (matched && needle[matched] != c) matched = prefix[matched - 1];
        if (needle[matched] == c) ++matched;
        if (matched == needle.size()) {
            if (last && origins[head] != INT64_MIN) {
                hits.add(origins[head], end);
                matched = 0;
            } else matched = prefix[matched - 1];
        }
    }
};
}
