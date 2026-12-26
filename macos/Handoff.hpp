#pragma once
#include "Viewport.hpp"

namespace ichor {
// Cold path only. Serialize resolved cells rather than replaying the PTY.
// No title, query, clipboard, hyperlink or other side effects can escape.
inline void appendScalar(std::string &out, uint32_t cp) {
    if (cp < 32 || (cp >= 127 && cp <= 159) || cp > 0x10ffff ||
        (cp >= 0xd800 && cp <= 0xdfff)) cp = 0xfffd;
    if (cp < 128) { out += char(cp); return; }
    if (cp >= 0x10000) {
        out += char(0xf0 | (cp >> 18));
        out += char(0x80 | (cp >> 12 & 63));
    } else if (cp >= 0x800) out += char(0xe0 | (cp >> 12));
    if (cp >= 0x800) out += char(0x80 | (cp >> 6 & 63));
    else out += char(0xc0 | (cp >> 6));
    out += char(0x80 | (cp & 63));
}
inline void appendStyle(std::string &out, const ichor_IchorCell &c) {
    out += "\033[0";
    constexpr unsigned codes[] = {1,2,3,4,5,7,8,9};
    for (unsigned i = 0; i < 8; ++i)
        if (c.flags & (1u << i)) out += ";" + std::to_string(codes[i]);
    auto color = [&](uint32_t v, const char *channel) {
        if (v >> 24 == 1) out += channel + std::string(";5;") + std::to_string(v & 255);
        if (v >> 24 == 2) out += channel + std::string(";2;") + std::to_string(v >> 16 & 255)
            + ";" + std::to_string(v >> 8 & 255) + ";" + std::to_string(v & 255);
    };
    color(c.fg, ";38");
    color(c.bg, ";48");
    out += 'm';
}
inline bool appendScreen(std::string &out, uint64_t h, const ichor_IchorView &v, bool primary) {
    std::vector<ichor_IchorCell> cells(v.cols);
    auto read = primary ? ichor_read_primary_row : ichor_read_row;
    auto marks = primary ? ichor_primary_cluster : ichor_cluster;
    ichor_IchorResume state = {};
    if (!ichor_resume_state(h, primary, &state)) return false;
    const auto start = v.history_rows - std::min(v.history_rows, 1200u);
    uint32_t continued = 0;
    for (uint32_t y = start; y < v.history_rows + v.rows; ++y) {
        if (!read(h, y, cells.data(), v.cols)) return false;
        if (continued) {
            const auto needed = v.cols - (v.cols > 1 && cells[1].scalar == 0);
            if (continued - 1 < needed) out.append(needed - (continued - 1), ' ');
        } else if (y != start) out += "\r\n";
        const auto wrap = ichor_wrap_columns(h, y, primary);
        unsigned end = wrap ? std::min(wrap - 1, v.cols) : v.cols;
        while (!wrap && end && cells[end-1].scalar == 32 && !cells[end-1].mark &&
               !cells[end-1].bg && !cells[end-1].flags) --end;
        if (continued && !end) end = 1;
        continued = wrap ? end + 1 : 0;
        ichor_IchorCell style = {};
        for (unsigned x = 0; x < end; ++x) {
            const auto &c = cells[x];
            if (!c.scalar) continue;
            if (style.fg != c.fg || style.bg != c.bg || style.flags != c.flags) {
                appendStyle(out, c);
                style = c;
            }
            uint32_t seq[16];
            auto count = c.mark ? marks(h, y, x, seq, 16) : 0;
            if (!count || count > 16) appendScalar(out, c.scalar);
            else for (unsigned i = 0; i < count; ++i) appendScalar(out, seq[i]);
        }
        if (style.flags || style.fg || style.bg) out += "\033[0m";
    }
    if (state.top || state.bottom + 1 != v.rows)
        out += "\033[" + std::to_string(state.top + 1) + ";" + std::to_string(state.bottom + 1) + "r";
    unsigned y = v.cursor_y;
    if (state.origin && y >= state.top) {
        out += "\033[?6h";
        y -= state.top;
    }
    out += "\033[" + std::to_string(y + 1) + ";" + std::to_string(v.cursor_x + 1) + "H";
    if (!primary && !state.autowrap) out += "\033[?7l";
    if (!primary && state.insert) out += "\033[4h";
    if (state.fg || state.bg || state.flags)
        appendStyle(out, ichor_IchorCell{0, 0, state.fg, state.bg, state.flags});
    out += v.cursor_visible ? "\033[?25h" : "\033[?25l";
    return true;
}
inline std::string checkpoint(const Viewport &port, uint32_t modes) {
    ichor_IchorView active = {}, primary = {};
    if (!ichor_active_view(port.handle, &active)) return {};
    std::string out = "\030\033\\\033c\033[3J";
    if (active.alternate) {
        if (!ichor_primary_view(port.handle, &primary) || !appendScreen(out, port.handle, primary, true)) return {};
        out += "\033[?1049h";
    }
    if (!appendScreen(out, port.handle, active, false)) return {};
    if (port.state.application_cursor) out += "\033[?1h";
    if (port.state.bracketed_paste) out += "\033[?2004h";
    constexpr unsigned tracking[] = {1000, 1002, 1003, 1006, 1004};
    for (unsigned i = 0; i < 5; ++i)
        if (modes & (1u << i)) out += "\033[?" + std::to_string(tracking[i]) + "h";
    if (unsigned kitty = (modes >> 8) & 31) out += "\033[=" + std::to_string(kitty) + "u";
    return out;
}
}
