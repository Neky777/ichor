#import <AppKit/AppKit.h>
#include "KeyEncoding.hpp"
#include <cassert>
#include <cstdio>
#include <string>

static int failures;

static std::string hex(NSData *d) {
    if (!d) return "nil";
    std::string s;
    char b[4];
    const unsigned char *p = (const unsigned char *)d.bytes;
    for (NSUInteger i = 0; i < d.length; ++i) {
        std::snprintf(b, sizeof b, "%02x", (unsigned)p[i]);
        if (i) s += ' ';
        s += b;
    }
    return s;
}

static void expect(const char *name, NSData *got, const std::string &want) {
    NSData *w = [NSData dataWithBytes:want.data() length:want.size()];
    if (!got || ![got isEqualToData:w]) {
        std::fprintf(stderr, "FAIL %s: got [%s] want [%s]\n", name, hex(got).c_str(), hex(w).c_str());
        ++failures;
    }
}

static void expectNil(const char *name, NSData *got) {
    if (got) {
        std::fprintf(stderr, "FAIL %s: got [%s] want nil\n", name, hex(got).c_str());
        ++failures;
    }
}

enum : unsigned short {
    KC_A = 0x00, KC_S = 0x01, KC_D = 0x02, KC_F = 0x03, KC_H = 0x04, KC_G = 0x05,
    KC_Z = 0x06, KC_X = 0x07, KC_C = 0x08, KC_V = 0x09, KC_B = 0x0B, KC_Q = 0x0C,
    KC_W = 0x0D, KC_E = 0x0E, KC_R = 0x0F, KC_Y = 0x10, KC_T = 0x11,
    KC_1 = 0x12, KC_2 = 0x13, KC_3 = 0x14, KC_4 = 0x15, KC_6 = 0x16, KC_5 = 0x17,
    KC_9 = 0x19, KC_7 = 0x1A, KC_8 = 0x1C, KC_0 = 0x1D,
    KC_O = 0x1F, KC_U = 0x20, KC_LeftBracket = 0x21, KC_I = 0x22, KC_P = 0x23,
    KC_Return = 0x24, KC_L = 0x25, KC_J = 0x26, KC_K = 0x28,
    KC_N = 0x2D, KC_M = 0x2E,
    KC_Tab = 0x30, KC_Space = 0x31, KC_Delete = 0x33, KC_Escape = 0x35,
    KC_F17 = 0x40,
    KC_KeypadDecimal = 0x41, KC_KeypadMultiply = 0x43, KC_KeypadPlus = 0x45,
    KC_KeypadDivide = 0x4B, KC_KeypadEnter = 0x4C, KC_KeypadMinus = 0x4E,
    KC_F18 = 0x4F, KC_F19 = 0x50, KC_KeypadEquals = 0x51,
    KC_Keypad0 = 0x52, KC_Keypad1 = 0x53, KC_Keypad2 = 0x54, KC_Keypad3 = 0x55,
    KC_Keypad4 = 0x56, KC_Keypad5 = 0x57, KC_Keypad6 = 0x58, KC_Keypad7 = 0x59,
    KC_F20 = 0x5A, KC_Keypad8 = 0x5B, KC_Keypad9 = 0x5C,
    KC_F5 = 0x60, KC_F6 = 0x61, KC_F7 = 0x62, KC_F3 = 0x63, KC_F8 = 0x64,
    KC_F9 = 0x65, KC_F11 = 0x67,
    KC_F13 = 0x69, KC_F16 = 0x6A, KC_F14 = 0x6B, KC_F10 = 0x6D,
    KC_F12 = 0x6F, KC_F15 = 0x71,
    KC_F4 = 0x76, KC_F2 = 0x78, KC_F1 = 0x7A,
    KC_Home = 0x73, KC_PageUp = 0x74, KC_ForwardDelete = 0x75, KC_End = 0x77,
    KC_PageDown = 0x79, KC_Left = 0x7B, KC_Right = 0x7C, KC_Down = 0x7D, KC_Up = 0x7E
};

static const NSEventModifierFlags ModShift = NSEventModifierFlagShift;
static const NSEventModifierFlags ModOpt = NSEventModifierFlagOption;
static const NSEventModifierFlags ModCtrl = NSEventModifierFlagControl;
static const NSEventModifierFlags ModCmd = NSEventModifierFlagCommand;

static NSEvent *key(unsigned short code, NSEventModifierFlags flags, NSString *chars, NSString *raw) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                       modifierFlags:flags timestamp:0 windowNumber:0 context:nil
                          characters:chars charactersIgnoringModifiers:raw
                            isARepeat:NO keyCode:code];
}

int main() {
    @autoreleasepool {
        using namespace ichor;
        auto x10 = [](unsigned cb, unsigned x, unsigned y) {
            std::string s = "\x1b[M";
            s += (char)cb;
            s += (char)x;
            s += (char)y;
            return s;
        };
        const std::string nul1("\x00", 1);

        // Printable text without Ctrl, Cmd, unknown keys, nil event.
        expectNil("nil event", keyBytes(nil, false, 0));
        expectNil("plain letter", keyBytes(key(KC_A, 0, @"a", @"a"), false, 0));
        expectNil("shift letter", keyBytes(key(KC_A, ModShift, @"A", @"A"), false, 1));
        expectNil("plain space", keyBytes(key(KC_Space, 0, @" ", @" "), true, 1));
        expectNil("shift space", keyBytes(key(KC_Space, ModShift, @" ", @" "), false, 1));
        expectNil("option letter", keyBytes(key(KC_A, ModOpt, @"\u00e5", @"a"), false, 1));
        expectNil("unicode text", keyBytes(key(0x7F, 0, @"\u4eac", @"\u4eac"), false, 0));
        expectNil("digit text", keyBytes(key(KC_1, 0, @"1", @"1"), false, 0));
        expectNil("cmd letter", keyBytes(key(KC_A, ModCmd, @"a", @"a"), false, 0));
        assert(ichor::editingKey(key(KC_A, ModCmd, @"ф", @"ф")) == 'a');
        assert(ichor::editingKey(key(KC_C, ModCmd, @"с", @"с")) == 'c');
        assert(ichor::editingKey(key(KC_V, ModCmd, @"м", @"м")) == 'v');
        assert(ichor::editingKey(key(KC_C, ModCtrl, @"с", @"с")) == 0);
        assert(ichor::editingKey(key(KC_V, ModCmd | ModShift, @"М", @"М")) == 0);
        assert(ichor::editingKey(key(KC_C, ModCmd, @"j", @"j")) == 0);
        assert(ichor::editingKey(key(KC_J, ModCmd, @"c", @"c")) == 'c');
        expectNil("cmd left", keyBytes(key(KC_Left, ModCmd, @"", @""), false, 0));
        expectNil("cmd ctrl a", keyBytes(key(KC_A, ModCmd | ModCtrl, @"\x01", @"a"), false, 1));
        expectNil("unknown key", keyBytes(key(0x7F, 0, @"", @""), false, 0));

        // Return, Tab, Esc.
        expect("return", keyBytes(key(KC_Return, 0, @"\r", @"\r"), false, 0), "\r");
        expect("keypad enter", keyBytes(key(KC_KeypadEnter, 0, @"\r", @"\r"), false, 0), "\r");
        expect("shift return legacy", keyBytes(key(KC_Return, ModShift, @"\r", @"\r"), false, 0), "\r");
        expect("ctrl return legacy", keyBytes(key(KC_Return, ModCtrl, @"\r", @"\r"), false, 0), "\r");
        expect("alt return legacy", keyBytes(key(KC_Return, ModOpt, @"\r", @"\r"), false, 0), "\x1b\r");
        expect("ctrl alt return legacy", keyBytes(key(KC_Return, ModCtrl | ModOpt, @"\r", @"\r"), true, 0), "\x1b\r");
        expect("shift return kitty", keyBytes(key(KC_Return, ModShift, @"\r", @"\r"), false, 1), "\x1b[13;2u");
        expect("ctrl return kitty", keyBytes(key(KC_Return, ModCtrl, @"\r", @"\r"), false, 1), "\x1b[13;5u");
        expect("all return kitty", keyBytes(key(KC_Return, ModShift | ModOpt | ModCtrl, @"\r", @"\r"), false, 7), "\x1b[13;8u");
        expect("kitty flags=6 no disambiguate", keyBytes(key(KC_Return, ModShift, @"\r", @"\r"), false, 6), "\r");
        expect("kitty flags=2 no disambiguate", keyBytes(key(KC_Return, ModShift, @"\r", @"\r"), false, 2), "\r");

        expect("tab", keyBytes(key(KC_Tab, 0, @"\t", @"\t"), false, 0), "\t");
        expect("shift tab", keyBytes(key(KC_Tab, ModShift, @"\x1b[Z", @"\t"), true, 0), "\x1b[Z");
        expect("alt shift tab", keyBytes(key(KC_Tab, ModOpt | ModShift, @"\x1b[Z", @"\t"), false, 0), "\x1b\x1b[Z");
        expect("ctrl tab legacy", keyBytes(key(KC_Tab, ModCtrl, @"\t", @"\t"), false, 0), "\t");
        expect("alt ctrl tab legacy", keyBytes(key(KC_Tab, ModOpt | ModCtrl, @"\t", @"\t"), false, 0), "\x1b\t");
        expect("tab kitty", keyBytes(key(KC_Tab, 0, @"\t", @"\t"), false, 1), "\t");
        expect("shift tab kitty", keyBytes(key(KC_Tab, ModShift, @"\t", @"\t"), false, 1), "\x1b[9;2u");
        expect("ctrl shift tab kitty", keyBytes(key(KC_Tab, ModCtrl | ModShift, @"\t", @"\t"), false, 1), "\x1b[9;6u");
        expect("alt tab kitty", keyBytes(key(KC_Tab, ModOpt, @"\t", @"\t"), false, 1), "\x1b[9;3u");

        expect("esc", keyBytes(key(KC_Escape, 0, @"\x1b", @"\x1b"), false, 0), "\x1b");
        expect("alt esc", keyBytes(key(KC_Escape, ModOpt, @"\x1b", @"\x1b"), false, 0), "\x1b\x1b");
        expect("ctrl esc legacy", keyBytes(key(KC_Escape, ModCtrl, @"\x1b", @"\x1b"), false, 0), "\x1b");
        expect("esc kitty", keyBytes(key(KC_Escape, 0, @"\x1b", @"\x1b"), false, 1), "\x1b[27u");
        expect("shift esc kitty", keyBytes(key(KC_Escape, ModShift, @"\x1b", @"\x1b"), false, 1), "\x1b[27;2u");
        expect("ctrl esc kitty", keyBytes(key(KC_Escape, ModCtrl, @"\x1b", @"\x1b"), false, 1), "\x1b[27;5u");
        expect("alt ctrl shift esc kitty", keyBytes(key(KC_Escape, ModOpt | ModCtrl | ModShift, @"\x1b", @"\x1b"), false, 1), "\x1b[27;8u");

        // Backspace/Delete, Forward Delete, Home/End, Page Up/Down.
        expect("backspace", keyBytes(key(KC_Delete, 0, @"\x7f", @"\x7f"), false, 0), "\x7f");
        expect("shift backspace", keyBytes(key(KC_Delete, ModShift, @"\x7f", @"\x7f"), false, 0), "\x7f");
        expect("ctrl backspace", keyBytes(key(KC_Delete, ModCtrl, @"\x08", @"\x08"), false, 0), "\x08");
        expect("alt backspace", keyBytes(key(KC_Delete, ModOpt, @"\x7f", @"\x7f"), false, 0), "\x1b\x7f");
        expect("ctrl alt backspace", keyBytes(key(KC_Delete, ModCtrl | ModOpt, @"\x08", @"\x08"), false, 0), "\x1b\x08");
        expect("backspace kitty", keyBytes(key(KC_Delete, 0, @"\x7f", @"\x7f"), false, 1), "\x7f");
        expect("shift backspace kitty", keyBytes(key(KC_Delete, ModShift, @"\x7f", @"\x7f"), false, 1), "\x1b[127;2u");
        expect("ctrl backspace kitty", keyBytes(key(KC_Delete, ModCtrl, @"\x7f", @"\x7f"), false, 1), "\x1b[127;5u");
        expect("alt shift backspace kitty", keyBytes(key(KC_Delete, ModOpt | ModShift, @"\x7f", @"\x7f"), false, 1), "\x1b[127;4u");

        expect("forward delete", keyBytes(key(KC_ForwardDelete, 0, @"", @""), false, 0), "\x1b[3~");
        expect("shift forward delete", keyBytes(key(KC_ForwardDelete, ModShift, @"", @""), true, 0), "\x1b[3;2~");
        expect("ctrl alt forward delete kitty", keyBytes(key(KC_ForwardDelete, ModCtrl | ModOpt, @"", @""), false, 1), "\x1b[3;7~");

        expect("home", keyBytes(key(KC_Home, 0, @"", @""), false, 0), "\x1b[H");
        expect("home app", keyBytes(key(KC_Home, 0, @"", @""), true, 0), "\x1bOH");
        expect("shift home", keyBytes(key(KC_Home, ModShift, @"", @""), true, 0), "\x1b[1;2H");
        expect("end", keyBytes(key(KC_End, 0, @"", @""), false, 0), "\x1b[F");
        expect("end app kitty", keyBytes(key(KC_End, 0, @"", @""), true, 1), "\x1bOF");
        expect("ctrl end", keyBytes(key(KC_End, ModCtrl, @"", @""), true, 0), "\x1b[1;5F");
        expect("page up", keyBytes(key(KC_PageUp, 0, @"", @""), false, 0), "\x1b[5~");
        expect("alt page down", keyBytes(key(KC_PageDown, ModOpt, @"", @""), false, 0), "\x1b[6;3~");
        expect("shift ctrl page up", keyBytes(key(KC_PageUp, ModShift | ModCtrl, @"", @""), false, 0), "\x1b[5;6~");

        // Arrows, application cursor mode, xterm modifiers, Opt+word.
        expect("up", keyBytes(key(KC_Up, 0, @"", @""), false, 0), "\x1b[A");
        expect("up app", keyBytes(key(KC_Up, 0, @"", @""), true, 0), "\x1bOA");
        expect("down", keyBytes(key(KC_Down, 0, @"", @""), false, 0), "\x1b[B");
        expect("down app", keyBytes(key(KC_Down, 0, @"", @""), true, 0), "\x1bOB");
        expect("right", keyBytes(key(KC_Right, 0, @"", @""), false, 0), "\x1b[C");
        expect("right app", keyBytes(key(KC_Right, 0, @"", @""), true, 0), "\x1bOC");
        expect("left", keyBytes(key(KC_Left, 0, @"", @""), false, 0), "\x1b[D");
        expect("left app", keyBytes(key(KC_Left, 0, @"", @""), true, 0), "\x1bOD");
        expect("shift up", keyBytes(key(KC_Up, ModShift, @"", @""), true, 0), "\x1b[1;2A");
        expect("ctrl shift down", keyBytes(key(KC_Down, ModCtrl | ModShift, @"", @""), false, 1), "\x1b[1;6B");
        expect("opt left word", keyBytes(key(KC_Left, ModOpt, @"", @""), false, 0), "\x1b[1;3D");
        expect("opt right word", keyBytes(key(KC_Right, ModOpt, @"", @""), false, 0), "\x1b[1;3C");
        expect("opt shift left word", keyBytes(key(KC_Left, ModOpt | ModShift, @"", @""), true, 0), "\x1b[1;4D");

        // F1..F12.
        const struct { unsigned short code; const char *seq; } fkeys[] = {
            {KC_F1, "\x1bOP"}, {KC_F2, "\x1bOQ"}, {KC_F3, "\x1bOR"}, {KC_F4, "\x1bOS"},
            {KC_F5, "\x1b[15~"}, {KC_F6, "\x1b[17~"}, {KC_F7, "\x1b[18~"}, {KC_F8, "\x1b[19~"},
            {KC_F9, "\x1b[20~"}, {KC_F10, "\x1b[21~"}, {KC_F11, "\x1b[23~"}, {KC_F12, "\x1b[24~"},
        };
        for (unsigned i = 0; i < sizeof(fkeys) / sizeof(fkeys[0]); ++i) {
            char name[16];
            std::snprintf(name, sizeof name, "F%u", i + 1);
            expect(name, keyBytes(key(fkeys[i].code, 0, @"", @""), true, 0), fkeys[i].seq);
        }
        expect("shift F1", keyBytes(key(KC_F1, ModShift, @"", @""), false, 0), "\x1b[1;2P");
        expect("ctrl F3", keyBytes(key(KC_F3, ModCtrl, @"", @""), false, 0), "\x1b[1;5R");
        expect("alt shift F4 kitty", keyBytes(key(KC_F4, ModOpt | ModShift, @"", @""), false, 1), "\x1b[1;4S");
        expect("ctrl F5", keyBytes(key(KC_F5, ModCtrl, @"", @""), false, 0), "\x1b[15;5~");
        expect("ctrl alt shift F12", keyBytes(key(KC_F12, ModCtrl | ModOpt | ModShift, @"", @""), false, 0), "\x1b[24;8~");

        // F13..F20 have no xterm legacy form here; Kitty reports their
        // dedicated functional key numbers only when disambiguation is active.
        expectNil("F13 legacy drops", keyBytes(key(KC_F13, 0, @"", @""), false, 0));
        expectNil("F13 unsupported kitty flags drop", keyBytes(key(KC_F13, 0, @"", @""), false, 6));
        expect("F13 kitty", keyBytes(key(KC_F13, 0, @"", @""), false, 1), "\x1b[57376u");
        expect("F14 shift kitty", keyBytes(key(KC_F14, ModShift, @"", @""), false, 1), "\x1b[57377;2u");
        expect("F15 ctrl kitty", keyBytes(key(KC_F15, ModCtrl, @"", @""), false, 1), "\x1b[57378;5u");
        expect("F16 alt kitty", keyBytes(key(KC_F16, ModOpt, @"", @""), false, 1), "\x1b[57379;3u");
        expect("F17 all mods kitty", keyBytes(key(KC_F17, ModCtrl | ModOpt | ModShift, @"", @""), false, 1), "\x1b[57380;8u");
        expect("F18 kitty", keyBytes(key(KC_F18, 0, @"", @""), false, 1), "\x1b[57381u");
        expect("F19 alt kitty", keyBytes(key(KC_F19, ModOpt, @"", @""), false, 1), "\x1b[57382;3u");
        expect("F20 ctrl kitty", keyBytes(key(KC_F20, ModCtrl, @"", @""), false, 1), "\x1b[57383;5u");
        expectNil("cmd F13 stays hotkey", keyBytes(key(KC_F13, ModCmd, @"", @""), false, 1));

        // Kitty disambiguation reports every keypad key with its dedicated
        // code. Without the flag, legacy keypad text and Enter stay unchanged.
        expectNil("keypad 0 legacy stays text", keyBytes(key(KC_Keypad0, 0, @"0", @"0"), false, 0));
        expectNil("keypad 0 unsupported flags stays text", keyBytes(key(KC_Keypad0, 0, @"0", @"0"), false, 6));
        expect("keypad 0 kitty", keyBytes(key(KC_Keypad0, 0, @"0", @"0"), false, 1), "\x1b[57399u");
        expect("keypad 1 shift kitty", keyBytes(key(KC_Keypad1, ModShift, @"1", @"1"), false, 1), "\x1b[57400;2u");
        expect("keypad 7 ctrl alt kitty", keyBytes(key(KC_Keypad7, ModCtrl | ModOpt, @"7", @"7"), false, 1), "\x1b[57406;7u");
        expect("keypad 8 kitty", keyBytes(key(KC_Keypad8, 0, @"8", @"8"), false, 1), "\x1b[57407u");
        expect("keypad 9 kitty", keyBytes(key(KC_Keypad9, 0, @"9", @"9"), false, 1), "\x1b[57408u");
        expect("keypad decimal kitty", keyBytes(key(KC_KeypadDecimal, 0, @".", @"."), false, 1), "\x1b[57409u");
        expect("keypad divide ctrl kitty", keyBytes(key(KC_KeypadDivide, ModCtrl, @"/", @"/"), false, 1), "\x1b[57410;5u");
        expect("keypad multiply shift kitty", keyBytes(key(KC_KeypadMultiply, ModShift, @"*", @"*"), false, 1), "\x1b[57411;2u");
        expect("keypad minus alt kitty", keyBytes(key(KC_KeypadMinus, ModOpt, @"-", @"-"), false, 1), "\x1b[57412;3u");
        expect("keypad plus ctrl alt kitty", keyBytes(key(KC_KeypadPlus, ModCtrl | ModOpt, @"+", @"+"), false, 1), "\x1b[57413;7u");
        expect("keypad enter kitty", keyBytes(key(KC_KeypadEnter, 0, @"\r", @"\r"), false, 1), "\x1b[57414u");
        expect("keypad enter shift kitty", keyBytes(key(KC_KeypadEnter, ModShift, @"\r", @"\r"), false, 1), "\x1b[57414;2u");
        expect("keypad equals ctrl shift kitty", keyBytes(key(KC_KeypadEquals, ModCtrl | ModShift, @"=", @"="), false, 1), "\x1b[57415;6u");
        expectNil("cmd keypad enter stays hotkey", keyBytes(key(KC_KeypadEnter, ModCmd, @"\r", @"\r"), false, 1));

        // Ctrl+A..Z legacy, with modifiers, and kitty CSA u.
        const unsigned short letters[26] = {
            KC_A, KC_B, KC_C, KC_D, KC_E, KC_F, KC_G, KC_H, KC_I, KC_J, KC_K, KC_L, KC_M,
            KC_N, KC_O, KC_P, KC_Q, KC_R, KC_S, KC_T, KC_U, KC_V, KC_W, KC_X, KC_Y, KC_Z
        };
        for (int i = 0; i < 26; ++i) {
            NSString *s = [NSString stringWithFormat:@"%c", 'a' + i];
            std::string ctl(1, (char)(i + 1));
            std::string name = std::string("ctrl ") + char('a' + i);
            expect(name.c_str(), keyBytes(key(letters[i], ModCtrl, s, s), false, 0), ctl);
            expect((name + " shift legacy").c_str(), keyBytes(key(letters[i], ModCtrl | ModShift, s, s), false, 0), ctl);
            expect((name + " alt legacy").c_str(), keyBytes(key(letters[i], ModCtrl | ModOpt, s, s), false, 0), "\x1b" + ctl);
            expect((name + " kitty").c_str(), keyBytes(key(letters[i], ModCtrl, s, s), false, 1), "\x1b[" + std::to_string(97 + i) + ";5u");
        }
        expect("ctrl shift A kitty", keyBytes(key(KC_A, ModCtrl | ModShift, @"A", @"A"), false, 1), "\x1b[97;6u");
        expect("ctrl opt C kitty", keyBytes(key(KC_C, ModCtrl | ModOpt, @"c", @"c"), false, 1), "\x1b[99;7u");
        expect("ctrl alt shift Z kitty", keyBytes(key(KC_Z, ModCtrl | ModOpt | ModShift, @"Z", @"Z"), true, 1), "\x1b[122;8u");
        expect("ctrl A keycode fallback", keyBytes(key(KC_A, ModCtrl, @"", @""), false, 0), "\x01");
        expect("ctrl A keycode fallback kitty", keyBytes(key(KC_A, ModCtrl, @"", @""), false, 1), "\x1b[97;5u");
        expect("ctrl C cyrillic layout fallback", keyBytes(key(KC_C, ModCtrl, @"\x03", @"\u0441"), false, 0), "\x03");
        expect("ctrl C cyrillic layout fallback kitty", keyBytes(key(KC_C, ModCtrl, @"\x03", @"\u0441"), false, 1), "\x1b[99;5u");
        expect("ctrl A caps lock ignored", keyBytes(key(KC_A, ModCtrl | NSEventModifierFlagCapsLock, @"\x01", @"A"), false, 0), "\x01");
        expect("ctrl A caps lock kitty", keyBytes(key(KC_A, ModCtrl | NSEventModifierFlagCapsLock, @"\x01", @"A"), false, 1), "\x1b[97;5u");
        expect("ctrl [ legacy", keyBytes(key(KC_LeftBracket, ModCtrl, @"\x1b", @"["), false, 0), "\x1b");
        expect("ctrl [ kitty", keyBytes(key(KC_LeftBracket, ModCtrl, @"\x1b", @"["), false, 1), "\x1b[91;5u");
        expect("ctrl / legacy", keyBytes(key(0x2C, ModCtrl, @"\x1f", @"/"), false, 0), "\x1f");

        // Ctrl+Space includes the NUL byte.
        unichar zero = 0;
        NSString *nul = [NSString stringWithCharacters:&zero length:1];
        NSEvent *cs = key(KC_Space, ModCtrl, nul, @" ");
        expect("ctrl space NUL", keyBytes(cs, false, 0), nul1);
        expect("ctrl space NUL kitty", keyBytes(cs, false, 1), "\x1b[32;5u");
        expect("ctrl space keycode only", keyBytes(key(KC_Space, ModCtrl, @"", @""), false, 0), nul1);
        expect("ctrl shift space NUL", keyBytes(key(KC_Space, ModCtrl | ModShift, nul, @" "), false, 0), nul1);
        expect("ctrl alt space", keyBytes(key(KC_Space, ModCtrl | ModOpt, nul, @" "), false, 0), std::string("\x1b\x00", 2));
        expect("ctrl shift space kitty", keyBytes(key(KC_Space, ModCtrl | ModShift, nul, @" "), false, 1), "\x1b[32;6u");
        expect("ctrl alt space kitty", keyBytes(key(KC_Space, ModCtrl | ModOpt, nul, @" "), false, 1), "\x1b[32;7u");
        expect("ctrl alt shift space kitty", keyBytes(key(KC_Space, ModCtrl | ModOpt | ModShift, nul, @" "), false, 1), "\x1b[32;8u");

        // Russian/non-ASCII layouts: physical fallback for letters and shifted
        // punctuation, preserving legacy C0 bytes and unshifted Kitty codes.
        expect("ctrl W cyrillic legacy", keyBytes(key(KC_W, ModCtrl, @"\x17", @"\u0446"), false, 0), "\x17");
        expect("ctrl W cyrillic kitty", keyBytes(key(KC_W, ModCtrl, @"\x17", @"\u0446"), false, 1), "\x1b[119;5u");
        expect("ctrl shift A cyrillic kitty", keyBytes(key(KC_A, ModCtrl | ModShift, @"\x01", @"\u0424"), false, 1), "\x1b[97;6u");
        expect("ctrl shift 2 cyrillic legacy", keyBytes(key(KC_2, ModCtrl | ModShift, @"", @"\""), false, 0), nul1);
        expect("ctrl shift 2 cyrillic kitty", keyBytes(key(KC_2, ModCtrl | ModShift, @"", @"\""), false, 1), "\x1b[50;6u");
        expect("ctrl shift 6 cyrillic legacy", keyBytes(key(KC_6, ModCtrl | ModShift, @"\x1e", @":"), false, 0), "\x1e");
        expect("ctrl shift 6 cyrillic kitty", keyBytes(key(KC_6, ModCtrl | ModShift, @"\x1e", @":"), false, 1), "\x1b[54;6u");
        expect("ctrl shift slash cyrillic legacy", keyBytes(key(0x2C, ModCtrl | ModShift, @"\x7f", @","), false, 0), "\x7f");
        expect("ctrl shift slash cyrillic kitty", keyBytes(key(0x2C, ModCtrl | ModShift, @"\x7f", @","), false, 1), "\x1b[47;6u");
        expect("ctrl slash cyrillic legacy", keyBytes(key(0x2C, ModCtrl, @"\x1f", @"."), false, 0), "\x1f");
        expect("ctrl slash cyrillic kitty", keyBytes(key(0x2C, ModCtrl, @"\x1f", @"."), false, 1), "\x1b[47;5u");

        // Ctrl punctuation and digits: legacy C0 mappings and Kitty unshifted
        // key codes (for OpenCode Ctrl+- / Ctrl+. and Codex/Claude bindings).
        expect("ctrl minus legacy", keyBytes(key(0x1B, ModCtrl, @"-", @"-"), false, 0), "\x1f");
        expect("ctrl minus kitty", keyBytes(key(0x1B, ModCtrl, @"-", @"-"), false, 1), "\x1b[45;5u");
        expect("ctrl underscore legacy", keyBytes(key(0x1B, ModCtrl | ModShift, @"_", @"_"), false, 0), "\x1f");
        expect("ctrl underscore kitty", keyBytes(key(0x1B, ModCtrl | ModShift, @"_", @"_"), false, 1), "\x1b[45;6u");
        expectNil("ctrl period legacy", keyBytes(key(0x2F, ModCtrl, @"", @"."), false, 0));
        expect("ctrl period kitty", keyBytes(key(0x2F, ModCtrl, @"", @"."), false, 1), "\x1b[46;5u");
        expect("ctrl semicolon kitty", keyBytes(key(0x29, ModCtrl, @"", @";"), false, 1), "\x1b[59;5u");
        expect("ctrl shift semicolon kitty", keyBytes(key(0x29, ModCtrl | ModShift, @"", @":"), false, 1), "\x1b[59;6u");
        expect("ctrl comma kitty", keyBytes(key(0x2B, ModCtrl, @"", @","), false, 1), "\x1b[44;5u");
        expect("ctrl equal kitty", keyBytes(key(0x18, ModCtrl, @"", @"="), false, 1), "\x1b[61;5u");
        expect("ctrl grave kitty", keyBytes(key(0x32, ModCtrl, @"", @"`"), false, 1), "\x1b[96;5u");
        expect("ctrl tilde legacy", keyBytes(key(0x32, ModCtrl | ModShift, @"~", @"~"), false, 0), "\x1e");
        expect("ctrl tilde kitty", keyBytes(key(0x32, ModCtrl | ModShift, @"~", @"~"), false, 1), "\x1b[96;6u");
        expect("ctrl shift 2 US legacy", keyBytes(key(KC_2, ModCtrl | ModShift, @"", @"@"), false, 0), nul1);
        expect("ctrl shift 2 US kitty", keyBytes(key(KC_2, ModCtrl | ModShift, @"", @"@"), false, 1), "\x1b[50;6u");
        expect("ctrl shift 6 US legacy", keyBytes(key(KC_6, ModCtrl | ModShift, @"", @"^"), false, 0), "\x1e");
        expect("ctrl shift 6 US kitty", keyBytes(key(KC_6, ModCtrl | ModShift, @"", @"^"), false, 1), "\x1b[54;6u");
        expect("ctrl shift slash US legacy", keyBytes(key(0x2C, ModCtrl | ModShift, @"", @"?"), false, 0), "\x7f");
        expect("ctrl shift slash US kitty", keyBytes(key(0x2C, ModCtrl | ModShift, @"", @"?"), false, 1), "\x1b[47;6u");
        expect("ctrl 3 legacy", keyBytes(key(KC_3, ModCtrl, @"", @"3"), false, 0), "\x1b");
        expect("ctrl 3 kitty", keyBytes(key(KC_3, ModCtrl, @"", @"3"), false, 1), "\x1b[51;5u");
        expect("ctrl 8 legacy", keyBytes(key(KC_8, ModCtrl, @"", @"8"), false, 0), "\x7f");
        expect("ctrl 8 kitty", keyBytes(key(KC_8, ModCtrl, @"", @"8"), false, 1), "\x1b[56;5u");

        // Codex / OpenCode / Claude Code editing and word deletion keys.
        expect("ctrl J newline legacy", keyBytes(key(KC_J, ModCtrl, @"\n", @"j"), false, 0), "\n");
        expect("ctrl J newline kitty", keyBytes(key(KC_J, ModCtrl, @"\n", @"j"), false, 1), "\x1b[106;5u");
        expect("ctrl M newline legacy", keyBytes(key(KC_M, ModCtrl, @"\r", @"m"), false, 0), "\r");
        expect("ctrl M newline kitty", keyBytes(key(KC_M, ModCtrl, @"\r", @"m"), false, 1), "\x1b[109;5u");
        expect("ctrl shift backspace legacy", keyBytes(key(KC_Delete, ModCtrl | ModShift, @"\x08", @"\x08"), false, 0), "\x08");
        expect("ctrl shift backspace kitty", keyBytes(key(KC_Delete, ModCtrl | ModShift, @"\x08", @"\x08"), false, 1), "\x1b[127;6u");
        expect("ctrl delete forward word legacy", keyBytes(key(KC_ForwardDelete, ModCtrl, @"", @""), false, 0), "\x1b[3;5~");
        expect("alt delete forward word legacy", keyBytes(key(KC_ForwardDelete, ModOpt, @"", @""), false, 0), "\x1b[3;3~");
        expect("ctrl shift delete forward word", keyBytes(key(KC_ForwardDelete, ModCtrl | ModShift, @"", @""), false, 0), "\x1b[3;6~");
        expect("ctrl left word legacy", keyBytes(key(KC_Left, ModCtrl, @"", @""), false, 0), "\x1b[1;5D");
        expect("ctrl right word legacy", keyBytes(key(KC_Right, ModCtrl, @"", @""), false, 0), "\x1b[1;5C");
        expect("alt up legacy", keyBytes(key(KC_Up, ModOpt, @"", @""), false, 0), "\x1b[1;3A");
        expect("alt shift right selection", keyBytes(key(KC_Right, ModOpt | ModShift, @"", @""), true, 0), "\x1b[1;4C");
        expect("insert", keyBytes(key(0x72, 0, @"", @""), false, 0), "\x1b[2~");
        expect("shift insert", keyBytes(key(0x72, ModShift, @"", @""), false, 0), "\x1b[2;2~");

        // Option text/dead-key composition and Command hotkeys stay with AppKit/IME.
        expectNil("option D symbol stays text", keyBytes(key(KC_D, ModOpt, @"\u2202", @"d"), false, 1));
        expectNil("option E dead key stays text", keyBytes(key(KC_E, ModOpt, @"\u00b4", @"e"), false, 0));
        expectNil("cmd backspace stays hotkey", keyBytes(key(KC_Delete, ModCmd, @"\x7f", @"\x7f"), false, 1));

        // Mouse: SGR 1006.
        expect("SGR left press", mouseBytes(0, false, 0, 0, 0, true), "\x1b[<0;1;1M");
        expect("SGR left release", mouseBytes(0, true, 0, 0, 0, true), "\x1b[<0;1;1m");
        expect("SGR middle press", mouseBytes(1, false, 9, 4, 0, true), "\x1b[<1;10;5M");
        expect("SGR right press", mouseBytes(2, false, 9, 4, 0, true), "\x1b[<2;10;5M");
        expect("SGR right release mods", mouseBytes(2, true, 9, 4, ModShift | ModOpt | ModCtrl, true), "\x1b[<30;10;5m");
        expect("SGR drag", mouseBytes(32, false, 4, 2, 0, true), "\x1b[<32;5;3M");
        expect("SGR motion alt", mouseBytes(35, false, 4, 2, ModOpt, true), "\x1b[<43;5;3M");
        expect("SGR wheel up", mouseBytes(64, false, 0, 0, 0, true), "\x1b[<64;1;1M");
        expect("SGR wheel down ctrl", mouseBytes(65, false, 1, 2, ModCtrl, true), "\x1b[<81;2;3M");
        expect("SGR cmd ignored", mouseBytes(0, false, 0, 0, ModCmd | NSEventModifierFlagCapsLock, true), "\x1b[<0;1;1M");
        expect("SGR negative clamp", mouseBytes(0, false, -5, -2, 0, true), "\x1b[<0;1;1M");
        expect("SGR large clamp", mouseBytes(0, false, 100000, 100000, 0, true), "\x1b[<0;9999;9999M");
        expect("SGR mid coords", mouseBytes(0, false, 500, 1234, 0, true), "\x1b[<0;501;1235M");
        expectNil("SGR negative button", mouseBytes(-1, false, 0, 0, 0, true));
        expectNil("SGR oversized button", mouseBytes(300, false, 0, 0, 0, true));
        expectNil("SGR button+mods overflow", mouseBytes(240, false, 0, 0, ModCtrl, true));

        // Mouse: legacy X10/VT ESC [ M Cb Cx Cy.
        expect("X10 left press", mouseBytes(0, false, 0, 0, 0, false), x10(32, 33, 33));
        expect("X10 left release", mouseBytes(0, true, 0, 0, 0, false), x10(35, 33, 33));
        expect("X10 middle press", mouseBytes(1, false, 9, 4, 0, false), x10(33, 42, 37));
        expect("X10 right release ignores button", mouseBytes(2, true, 9, 4, ModCtrl, false), x10(51, 42, 37));
        expect("X10 drag shift", mouseBytes(32, false, 4, 2, ModShift, false), x10(68, 37, 35));
        expect("X10 no-button motion", mouseBytes(35, false, 4, 2, ModShift, false), x10(71, 37, 35));
        expect("X10 wheel up", mouseBytes(64, false, 10, 5, 0, false), x10(96, 43, 38));
        expect("X10 wheel down alt", mouseBytes(65, false, 0, 0, ModOpt, false), x10(105, 33, 33));
        expect("X10 all mods right", mouseBytes(2, false, 100, 50, ModShift | ModOpt | ModCtrl, false), x10(62, 133, 83));
        expect("X10 coord clamp", mouseBytes(0, false, 300, 500, 0, false), x10(32, 255, 255));
        expect("X10 negative clamp", mouseBytes(0, false, -5, -2, 0, false), x10(32, 33, 33));
        expectNil("X10 oversized button", mouseBytes(250, false, 0, 0, 0, false));
        expectNil("X10 button+mods overflow", mouseBytes(220, false, 0, 0, ModCtrl, false));

        if (failures) {
            std::fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        std::puts("PASS: key encoding (legacy, xterm, kitty disambiguate) and mouse (SGR, X10)");
    }
    return 0;
}
