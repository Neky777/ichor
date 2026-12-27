#pragma once
// Pure macOS key and mouse byte encoder for ICHOR.
// Reads only the arguments, the passed NSEvent fields and the passed flags.

#import <AppKit/AppKit.h>
#include <algorithm>
#include <cstdint>
#include <string>

namespace ichor {
namespace detail {

inline NSData *data(const std::string &s) {
    return s.empty() ? nil : [NSData dataWithBytes:s.data() length:(NSUInteger)s.size()];
}

// kitty CSI u: CSI code ; modifier u (modifier omitted when it is 1).
inline std::string csiU(uint32_t code, unsigned mod) {
    std::string s = "\x1b[" + std::to_string(code);
    if (mod > 1) s += ";" + std::to_string(mod);
    s += 'u';
    return s;
}

// xterm/kitty CSI number ; modifier ~ (modifier omitted when it is 1).
inline std::string csiTilde(unsigned code, unsigned mod) {
    std::string s = "\x1b[" + std::to_string(code);
    if (mod > 1) s += ";" + std::to_string(mod);
    s += '~';
    return s;
}

// Arrow/Home/End/F1-F4: unmodified is CSI or SS3; modified is CSI 1 ; mod final.
inline std::string csiFinal(char final, unsigned mod, bool ss3) {
    if (mod > 1) return "\x1b[1;" + std::to_string(mod) + final;
    std::string s = ss3 ? "\x1bO" : "\x1b[";
    s += final;
    return s;
}

// xterm/kitty modifier parameter: 1 + Shift(1) + Option/Meta(2) + Control(4).
inline unsigned modifiers(NSEventModifierFlags flags) {
    return 1u + ((flags & NSEventModifierFlagShift) ? 1u : 0u)
              + ((flags & NSEventModifierFlagOption) ? 2u : 0u)
              + ((flags & NSEventModifierFlagControl) ? 4u : 0u);
}

// US ANSI keyCode -> unshifted base character, for Ctrl shortcuts when the
// layout or synthetic event does not provide ASCII text.
inline char ansiBase(unsigned short code) {
    static constexpr char table[51] = {
        'a','s','d','f','h','g','z','x','c','v','\0','b','q','w','e','r','y','t',
        '1','2','3','4','6','5','=','9','7','-','8','0',']','o','u','[','i','p','\0',
        'l','j','\'','k',';','\\',',','/','n','m','.','\0',' ','`'
    };
    return size_t(code) < sizeof(table) ? table[code] : '\0';
}

// US ANSI shifted character for the physical-key fallback.
inline char ansiShift(char c) {
    if (c >= 'a' && c <= 'z') return char(c - 'a' + 'A');
    if (c >= '1' && c <= '9') return "!@#$%^&*("[c - '1'];
    switch (c) {
        case '0': return ')';
        case '-': return '_';
        case '=': return '+';
        case '[': return '{';
        case ']': return '}';
        case '\\': return '|';
        case ';': return ':';
        case '\'': return '"';
        case ',': return '<';
        case '.': return '>';
        case '/': return '?';
        case '`': return '~';
        default: return c;
    }
}

// Kitty disambiguation replaces keypad legacy aliases with dedicated key
// codes. Zero means the key is not on the numeric keypad.
inline uint32_t kittyKeypad(unsigned short code) {
    switch (code) {
        case 0x52: return 57399; // Keypad 0
        case 0x53: return 57400; // Keypad 1
        case 0x54: return 57401; // Keypad 2
        case 0x55: return 57402; // Keypad 3
        case 0x56: return 57403; // Keypad 4
        case 0x57: return 57404; // Keypad 5
        case 0x58: return 57405; // Keypad 6
        case 0x59: return 57406; // Keypad 7
        case 0x5B: return 57407; // Keypad 8
        case 0x5C: return 57408; // Keypad 9
        case 0x41: return 57409; // Keypad Decimal
        case 0x4B: return 57410; // Keypad Divide
        case 0x43: return 57411; // Keypad Multiply
        case 0x4E: return 57412; // Keypad Subtract
        case 0x45: return 57413; // Keypad Add
        case 0x4C: return 57414; // Keypad Enter
        case 0x51: return 57415; // Keypad Equal
        default: return 0;
    }
}

inline bool asciiLetter(unichar c, char &lower) {
    if (c >= 'a' && c <= 'z') { lower = char(c); return true; }
    if (c >= 'A' && c <= 'Z') { lower = char(c - 'A' + 'a'); return true; }
    return false;
}

// Legacy terminal Ctrl mapping of produced ASCII characters to C0 bytes.
inline bool ctrlByte(unichar c, uint8_t &byte) {
    if (c >= 'a' && c <= 'z') { byte = uint8_t(c - 'a' + 1); return true; }
    if (c >= 'A' && c <= 'Z') { byte = uint8_t(c - 'A' + 1); return true; }
    switch (c) {
        case ' ': case '2': case '@': byte = 0; return true;
        case '3': byte = 27; return true;
        case '4': byte = 28; return true;
        case '5': byte = 29; return true;
        case '6': case '^': byte = 30; return true;
        case '7': byte = 31; return true;
        case '8': byte = 127; return true;
        case '/': case '-': case '_': byte = 31; return true;
        case '[': byte = 27; return true;
        case '\\': byte = 28; return true;
        case ']': byte = 29; return true;
        case '?': byte = 127; return true;
        case '~': byte = 30; return true;
        default: return false;
    }
}

} // namespace detail

// Keep AppKit menu equivalents on Latin layouts (including Dvorak).
// With Cyrillic keys use the physical shortcut, never the composed text.
inline char editingKey(NSEvent *event) {
    constexpr auto mask = NSEventModifierFlagCommand | NSEventModifierFlagShift |
                          NSEventModifierFlagControl | NSEventModifierFlagOption;
    if ((event.modifierFlags & mask) != NSEventModifierFlagCommand) return 0;
    NSString *raw = event.charactersIgnoringModifiers;
    char key = 0;
    if (raw.length == 1 && [raw characterAtIndex:0] < 128)
        detail::asciiLetter([raw characterAtIndex:0], key);
    else
        key = detail::ansiBase(event.keyCode);
    return key == 'a' || key == 'c' || key == 'v' ? key : 0;
}

// keyBytes returns nil for Cmd, unknown keys, and printable text without Ctrl
// (the caller handles text through interpretKeyEvents/IME, including Option
// composed characters and dead keys). With kittyFlags bit 0 (disambiguate),
// Esc, modified C0 keys and all Ctrl+ASCII combinations use CSI u, and keypad
// keys and F13-F20 use their Kitty functional key numbers.
inline NSData *keyBytes(NSEvent *event, bool applicationCursor, uint32_t kittyFlags) {
    if (!event) return nil;
    const NSEventModifierFlags flags = event.modifierFlags;
    if (flags & NSEventModifierFlagCommand) return nil;
    const bool shift = (flags & NSEventModifierFlagShift) != 0;
    const bool alt = (flags & NSEventModifierFlagOption) != 0;
    const bool ctrl = (flags & NSEventModifierFlagControl) != 0;
    const unsigned mod = detail::modifiers(flags);
    const bool kitty = (kittyFlags & 1u) != 0;
    const bool app = applicationCursor;

    if (kitty) {
        if (const uint32_t keypad = detail::kittyKeypad(event.keyCode))
            return detail::data(detail::csiU(keypad, mod));
    }

    switch (event.keyCode) {
        case 0x24: case 0x4C: // Return, keypad Enter
            if (kitty) return mod > 1 ? detail::data(detail::csiU(13, mod)) : detail::data("\r");
            return detail::data(alt ? "\x1b\r" : "\r");
        case 0x30: // Tab
            if (kitty) return mod > 1 ? detail::data(detail::csiU(9, mod)) : detail::data("\t");
            if (shift) return detail::data(alt ? "\x1b\x1b[Z" : "\x1b[Z");
            return detail::data(alt ? "\x1b\t" : "\t");
        case 0x35: // Escape
            if (kitty) return detail::data(detail::csiU(27, mod));
            return detail::data(alt ? "\x1b\x1b" : "\x1b");
        case 0x33: { // Delete (Backspace)
            if (kitty) return mod > 1 ? detail::data(detail::csiU(127, mod)) : detail::data("\x7f");
            const char c = ctrl ? '\x08' : '\x7f';
            return detail::data(alt ? std::string("\x1b") + c : std::string(1, c));
        }
        case 0x75: return detail::data(detail::csiTilde(3, mod)); // Forward Delete
        case 0x72: return detail::data(detail::csiTilde(2, mod)); // Insert (Help)
        case 0x73: return detail::data(detail::csiFinal('H', mod, app)); // Home
        case 0x77: return detail::data(detail::csiFinal('F', mod, app)); // End
        case 0x74: return detail::data(detail::csiTilde(5, mod)); // Page Up
        case 0x79: return detail::data(detail::csiTilde(6, mod)); // Page Down
        case 0x7E: return detail::data(detail::csiFinal('A', mod, app)); // Up
        case 0x7D: return detail::data(detail::csiFinal('B', mod, app)); // Down
        case 0x7C: return detail::data(detail::csiFinal('C', mod, app)); // Right (Opt+Right word)
        case 0x7B: return detail::data(detail::csiFinal('D', mod, app)); // Left (Opt+Left word)
        case 0x7A: return detail::data(detail::csiFinal('P', mod, true)); // F1
        case 0x78: return detail::data(detail::csiFinal('Q', mod, true)); // F2
        case 0x63: return detail::data(detail::csiFinal('R', mod, true)); // F3
        case 0x76: return detail::data(detail::csiFinal('S', mod, true)); // F4
        case 0x60: return detail::data(detail::csiTilde(15, mod)); // F5
        case 0x61: return detail::data(detail::csiTilde(17, mod)); // F6
        case 0x62: return detail::data(detail::csiTilde(18, mod)); // F7
        case 0x64: return detail::data(detail::csiTilde(19, mod)); // F8
        case 0x65: return detail::data(detail::csiTilde(20, mod)); // F9
        case 0x6D: return detail::data(detail::csiTilde(21, mod)); // F10
        case 0x67: return detail::data(detail::csiTilde(23, mod)); // F11
        case 0x6F: return detail::data(detail::csiTilde(24, mod)); // F12
        case 0x69: return kitty ? detail::data(detail::csiU(57376, mod)) : nil; // F13
        case 0x6B: return kitty ? detail::data(detail::csiU(57377, mod)) : nil; // F14
        case 0x71: return kitty ? detail::data(detail::csiU(57378, mod)) : nil; // F15
        case 0x6A: return kitty ? detail::data(detail::csiU(57379, mod)) : nil; // F16
        case 0x40: return kitty ? detail::data(detail::csiU(57380, mod)) : nil; // F17
        case 0x4F: return kitty ? detail::data(detail::csiU(57381, mod)) : nil; // F18
        case 0x50: return kitty ? detail::data(detail::csiU(57382, mod)) : nil; // F19
        case 0x5A: return kitty ? detail::data(detail::csiU(57383, mod)) : nil; // F20
        default: break;
    }

    if (!ctrl) return nil; // printable text / unknown keys go to interpretKeyEvents/IME

    // Resolve the physical unshifted ASCII key so Ctrl shortcuts survive
    // Cyrillic and other non-ASCII layouts. ASCII letters use their labelled
    // key; punctuation uses the US physical base, which also keeps Ctrl+?
    // and Ctrl+_ on their unshifted key codes for Kitty CSI u.
    NSString *raw = event.charactersIgnoringModifiers;
    const bool hasRaw = raw.length == 1;
    const unichar rawChar = hasRaw ? [raw characterAtIndex:0] : 0;
    char base = 0;
    char lower = 0;
    if (hasRaw && detail::asciiLetter(rawChar, lower)) {
        base = lower;
    } else {
        const char physical = detail::ansiBase(event.keyCode);
        if (physical) base = physical;
        else if (hasRaw && rawChar >= 0x20 && rawChar < 0x7f) base = static_cast<char>(rawChar);
    }

    // Kitty disambiguation: every Ctrl+ASCII key uses its unshifted codepoint
    // plus modifier flags, including punctuation such as Ctrl+. and Ctrl+-.
    if (kitty) {
        if (!base) return nil;
        return detail::data(detail::csiU(static_cast<uint32_t>(static_cast<unsigned char>(base)), mod));
    }

    if (!base) return nil;
    char produced = base;
    if (!(base >= 'a' && base <= 'z')) {
        const char shifted = detail::ansiShift(base);
        if (shift) produced = shifted;
        else if (hasRaw && rawChar == static_cast<unichar>(static_cast<unsigned char>(shifted)))
            produced = shifted;
    }
    uint8_t byte = 0;
    bool known = detail::ctrlByte(static_cast<unsigned char>(produced), byte);
    if (!known && produced != base) known = detail::ctrlByte(static_cast<unsigned char>(base), byte);
    if (!known) {
        NSString *chars = event.characters;
        if (chars.length == 1) {
            const unichar c = [chars characterAtIndex:0];
            if (c == 0) known = detail::ctrlByte(' ', byte);
            else if (c < 0x20 || c == 0x7f) { byte = static_cast<uint8_t>(c); known = true; }
        }
    }
    if (!known) return nil;
    std::string out;
    if (alt) out += '\x1b';
    out += static_cast<char>(byte);
    return detail::data(out);
}

// mouseBytes takes an xterm button code (0/1/2 press, 32+motion, 64/65 wheel)
// and zero-based col/row. SGR 1006: CSI < Cb ; Cx ; Cy M/m. Legacy X10/VT:
// ESC [ M Cb Cx Cy with one-byte clamping (coordinates <= 223, Cb <= 255).
// Modifiers: Shift=4, Option/Meta=8, Control=16; Cmd is ignored.
inline NSData *mouseBytes(int button, bool release, int col, int row,
                          NSEventModifierFlags flags, bool sgr) {
    if (button < 0 || button > 255) return nil;
    const unsigned mod = ((flags & NSEventModifierFlagShift) ? 4u : 0u)
                       + ((flags & NSEventModifierFlagOption) ? 8u : 0u)
                       + ((flags & NSEventModifierFlagControl) ? 16u : 0u);
    if (sgr) {
        const unsigned cb = static_cast<unsigned>(button) + mod;
        if (cb > 255) return nil;
        const int x = std::clamp(col, 0, 9998) + 1;
        const int y = std::clamp(row, 0, 9998) + 1;
        std::string s = "\x1b[<" + std::to_string(cb) + ";" + std::to_string(x) + ";" + std::to_string(y);
        s += release ? 'm' : 'M';
        return detail::data(s);
    }
    // Legacy release is always code 3; the pressed button is not preserved.
    const unsigned cb = (release ? 3u : static_cast<unsigned>(button)) + mod;
    if (cb > 223) return nil; // cb + 32 must fit one byte
    const unsigned char seq[6] = {
        0x1b, '[', 'M',
        static_cast<unsigned char>(cb + 32),
        static_cast<unsigned char>(std::clamp(col, 0, 222) + 33),
        static_cast<unsigned char>(std::clamp(row, 0, 222) + 33)
    };
    return [NSData dataWithBytes:seq length:sizeof(seq)];
}

} // namespace ichor
