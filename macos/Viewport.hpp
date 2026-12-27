#pragma once
#include "ichor.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <string>
#include <vector>

// A reader owns its scroll position. Signed row numbers allow a resized
// buffer to retain history even when its archive counter starts over.
namespace ichor {
struct Point {
    int64_t line;
    uint32_t x;
    bool operator<(Point other) const {
        return line < other.line || (line == other.line && x < other.x);
    }
};

inline unsigned cluster(uint64_t handle, uint32_t row, uint32_t x,
                        const ichor_IchorCell &cell, uint32_t (&out)[16]) {
    if (!cell.scalar) return 0;
    if (cell.mark) {
        auto n = ichor_cluster(handle, row, x, out, 16);
        if (n && n <= 16) return (unsigned)n;
    }
    out[0] = cell.scalar;
    return 1;
}

struct Viewport {
    uint64_t handle = 0;
    ichor_IchorStatus state = {};
    uint32_t cols = 0, rows = 0, offset = 0;
    Point anchor = {}, tip = {};
    bool selecting = false, anchored = false;
    int64_t first() const { return int64_t(state.archived) - state.history_rows; }
    int64_t top() const { return int64_t(state.archived) - offset; }
    uint32_t ordinal(int64_t line) const { return uint32_t(line - first()); }

    bool sync(uint32_t width, uint32_t height) {
        if (!width || !height) return false;
        ichor_IchorStatus s = {};
        if (!ichor_status(handle, &s)) return false;
        // Height-only resizing moves retained rows without rewrapping them.
        // When the cursor moves up, archived advances by the same amount.
        if (s.generation != state.generation || width != cols) {
            offset = 0;
            anchored = selecting = false;
        } else if (offset) {
            offset = (uint32_t)std::clamp<int64_t>(int64_t(s.archived) - top(), 0, s.history_rows);
        }
        state = s;
        cols = width;
        rows = height;
        if (anchored && (std::min(anchor, tip).line < first() ||
                         std::max(anchor, tip).line >= int64_t(state.archived) + rows))
            anchored = selecting = false;
        return true;
    }

    void scroll(int amount) {
        offset = uint32_t(std::clamp<int64_t>(int64_t(offset) + amount, 0, state.history_rows));
    }
    void scrollTo(int64_t line) {
        offset = uint32_t(std::clamp<int64_t>(int64_t(state.archived) - line, 0, state.history_rows));
    }
    void reveal(int64_t start, int64_t end) {
        if (start >= top() && end < top() + rows) return;
        scrollTo(start - std::max<int64_t>(0, (rows - (end - start + 1)) / 2));
    }
    void follow() { offset = 0; anchored = selecting = false; }
    void all() {
        if (!cols || !rows) return;
        anchor = {first(), 0};
        tip = {top() + offset + rows - 1, cols - 1};
        anchored = selecting = true;
    }
    // Inclusive endpoints. A selection may extend beyond either edge.
    std::pair<size_t, size_t> visible() const {
        if (!selecting) return {0, 0};
        auto index = [&](Point p) { return (p.line - top()) * cols + p.x; };
        int64_t n = int64_t(cols) * rows;
        return {std::clamp<int64_t>(index(std::min(anchor, tip)), 0, n),
                std::clamp<int64_t>(index(std::max(anchor, tip)) + 1, 0, n)};
    }

    // Logical boundaries include retained history. Truncated portions
    // above the ring and explicit newlines always end the selection.
    int64_t lineStart(int64_t line) const {
        while (line > first() && ichor_soft_wrapped(handle, ordinal(line))) --line;
        return line;
    }
    int64_t lineEnd(int64_t line) const {
        const auto last = top() + offset + rows - 1;
        while (line < last && ichor_soft_wrapped(handle, ordinal(line + 1))) ++line;
        return line;
    }
    void begin(uint32_t x, uint32_t y, unsigned clicks, bool extend) {
        if (x >= cols || y >= rows) return;
        tip = {top() + y, x};
        if (extend && anchored) { selecting = true; return; }
        anchored = true;
        anchor = tip;
        selecting = clicks >= 2;
        if (clicks >= 3) {
            anchor = {lineStart(tip.line), 0};
            tip = {lineEnd(tip.line), cols - 1};
        }
        else if (clicks == 2) {
            std::vector<ichor_IchorCell> line(cols);
            if (!ichor_read_row(handle, ordinal(tip.line), line.data(), cols)) { selecting = false; return; }
            auto token = [&](uint32_t i) {
                uint32_t c = line[i].scalar;
                if (!c && i) c = line[i-1].scalar;
                if (c == 32) return 0;
                if (c >= 128 || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' || c == '/') return 1;
                return 2;
            };
            int mode = token(x);
            while (anchor.x && token(anchor.x - 1) == mode) --anchor.x;
            while (tip.x + 1 < cols && token(tip.x + 1) == mode) ++tip.x;
            if (mode != 1) return;
            while (!anchor.x && anchor.line > first()) {
                uint32_t row = ordinal(anchor.line - 1);
                uint32_t limit = ichor_wrap_columns(handle, row, 0);
                if (limit <= 1 || limit > cols + 1 || !ichor_read_row(handle, row, line.data(), cols)) break;
                uint32_t i = limit - 1;
                while (i && token(i - 1) == mode) --i;
                if (i == limit - 1) break;
                anchor = {anchor.line - 1, i};
            }
            while (tip.line + 1 < top() + offset + rows) {
                auto row = ordinal(tip.line);
                if (ichor_wrap_columns(handle, row, 0) != tip.x + 2 ||
                    !ichor_read_row(handle, row + 1, line.data(), cols) || token(0) != mode) break;
                tip = {tip.line + 1, 0};
                while (tip.x + 1 < cols && token(tip.x + 1) == mode) ++tip.x;
            }
        }
    }

    std::u32string text() const {
        std::u32string result;
        if (!selecting) return result;
        auto a = std::min(anchor, tip), b = std::max(anchor, tip);
        if (a.line < first() || b.line >= top() + offset + rows) return result;
        std::vector<ichor_IchorCell> cells(cols);
        bool join = false;
        for (int64_t i = a.line; i <= b.line; ++i) {
            uint32_t row = ordinal(i);
            if (!ichor_read_row(handle, row, cells.data(), cols)) return {};
            uint32_t start = i == a.line ? a.x : 0;
            uint32_t end = i == b.line ? b.x + 1 : cols;
            if (start && !cells[start].scalar) --start;
            if (i != a.line && !join) result.push_back('\n');
            const uint32_t width = i < b.line ? ichor_wrap_columns(handle, row, 0) : 0;
            join = width != 0;
            if (join) end = std::min(end, width - 1);
            else if (end == cols) {
                while (end > start && cells[end-1].scalar == 32 && !cells[end-1].mark) --end;
            }
            for (uint32_t x = start; x < end; ++x) {
                uint32_t seq[16];
                auto n = cluster(handle, row, x, cells[x], seq);
                for (unsigned j = 0; j < n; ++j) result.push_back(seq[j]);
            }
        }
        return result;
    }
};
}
