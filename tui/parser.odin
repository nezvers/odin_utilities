package tui

import "core:testing"
import "core:unicode/utf8"

// What a terminal sends, byte by byte, into events: UTF-8 text, control keys, `ESC [` and `ESC O` sequences (cursor keys, F keys, the kitty
// keyboard protocol's `CSI code ; modifiers u`, xterm's modifyOtherKeys, SGR mouse reports, focus, bracketed paste). No allocation: the
// state is a few fixed fields and the paste goes into the caller's buffer.

ParserState :: enum u8 {
    GROUND,
    ESCAPE,                                              // after ESC: a sequence follows, or this was the Escape key (see TuiParserFlush)
    CSI,                                                 // ESC [ ... until a final byte
    SS3,                                                 // ESC O and one more byte
    UTF8,
    APC,                                                 // ESC _ ... ESC \ : an answer of the kitty graphics protocol
    APC_ESCAPE,                                          // ESC inside of it
    DCS_INTRO,                                           // ESC P: the answer to XTVERSION (`ESC P > | name version ESC \`) or Alt+Shift+P
    DCS,
    DCS_ESCAPE,
}

PARAMETERS_MAX :: 8

Parser :: struct {
    state: ParserState,
    parameters: [PARAMETERS_MAX]int,
    parameter_count: int,
    parameter_open: bool,                                // a digit of the current parameter was seen
    sub_parameter: bool,                                 // after a ':': the rest of this parameter is not used (but the event type of the kitty protocol)
    sub_index: int,
    event: int,                                          // kitty: 1 press, 2 repeat, 3 release
    question: bool,                                      // `ESC [ ?` and `ESC [ <`: a private sequence
    less: bool,
    alt: bool,                                           // the Escape that started this was an Alt prefix
    glyph: [4]byte,
    glyph_count: int,
    glyph_need: int,
    in_paste: bool,
    paste: []byte,
    paste_length: int,
    paste_lost: bool,
    apc: [24]byte,                                       // the start of the string
    apc_length: int,
    dcs: [TERMINAL_VERSION_MAX + 2]byte,                 // the string of a DCS after its `>`: `| name version`
    dcs_length: int,
    marker: [6]byte,                                     // the last bytes of a paste: they tell when `ESC [ 2 0 1 ~` came
}

PASTE_END :: "\x1b[201~"

// For a backend: bytes the terminal sent.
TuiFeedBytes :: proc(t: ^Tui, bytes: []byte) {
    for b in bytes {
        TuiParserByte(t, b)
    }
}

// Nothing came for a moment: an Escape that nothing followed is the Escape key, a cut sequence is dropped.
TuiParserFlush :: proc(t: ^Tui) {
    p: ^Parser = &t.parser
    if p.state == .ESCAPE {
        TuiPushEvent(t, Key{code = .ESCAPE})
    }
    if p.state != .GROUND {
        p.state = .GROUND
        p.alt = false
    }
}

@(private = "file")
ModifiersOf :: proc(value: int) -> Modifiers {
    bits: int = max(value, 1) - 1                        // 1 is "none": the value is the bits plus one
    result: Modifiers
    if bits & 1 != 0 {
        result += {.SHIFT}
    }
    if bits & 2 != 0 {
        result += {.ALT}
    }
    if bits & 4 != 0 {
        result += {.CTRL}
    }
    if bits & 8 != 0 {
        result += {.SUPER}
    }
    return result
}

@(private = "file")
Parameter :: proc(p: ^Parser, index: int, fallback: int) -> int {
    if index < p.parameter_count && p.parameters[index] >= 0 {
        return p.parameters[index]
    }
    return fallback
}

@(private = "file")
Begin :: proc(p: ^Parser, state: ParserState) {
    p.state = state
    p.parameters = {}
    p.parameter_count = 0
    p.parameter_open = false
    p.sub_parameter = false
    p.sub_index = 0
    p.event = 0
    p.question = false
    p.less = false
}

// One byte of the terminal's input.
TuiParserByte :: proc(t: ^Tui, b: byte) {
    p: ^Parser = &t.parser
    if p.in_paste {
        TuiParserPaste(t, b)
        return
    }
    switch p.state {
    case .GROUND:
        Ground(t, b)
    case .ESCAPE:
        switch b {
        case '[':
            Begin(p, .CSI)
        case 'O':
            Begin(p, .SS3)
        case '_':
            p.state = .APC
            p.apc_length = 0
        case 'P':
            p.state = .DCS_INTRO
        case 0x1b:
            TuiPushEvent(t, Key{code = .ESCAPE})         // Escape twice: the first one was a key
        case:
            p.state = .GROUND
            p.alt = true                                 // ESC and then a key: that key with Alt
            Ground(t, b)
            p.alt = false
        }
    case .CSI:
        Csi(t, b)
    case .APC, .APC_ESCAPE:
        Apc(t, b)
    case .DCS_INTRO:
        if b == '>' {
            p.state = .DCS
            p.dcs_length = 0
        } else {
            p.state = .GROUND
            TuiPushEvent(t, Key{code = .CHARACTER, character = 'P', modifiers = {.ALT}})     // it was no answer: Alt+Shift+P
            Ground(t, b)
        }
    case .DCS, .DCS_ESCAPE:
        Dcs(t, b)
    case .SS3:
        p.state = .GROUND
        keys: string = "ABCDHFPQRS"
        codes: [10]KeyCode = {.UP, .DOWN, .RIGHT, .LEFT, .HOME, .END, .F1, .F2, .F3, .F4}
        for i in 0 ..< len(keys) {
            if keys[i] == b {
                TuiPushEvent(t, Key{code = codes[i]})
                return
            }
        }
    case .UTF8:
        if b & 0xC0 != 0x80 {
            p.state = .GROUND
            TuiPushEvent(t, Key{code = .CHARACTER, character = utf8.RUNE_ERROR})
            Ground(t, b)
            return
        }
        p.glyph[p.glyph_count] = b
        p.glyph_count += 1
        if p.glyph_count == p.glyph_need {
            p.state = .GROUND
            character, _ := utf8.decode_rune(p.glyph[:p.glyph_count])
            TuiPushEvent(t, Key{code = .CHARACTER, character = character, modifiers = {.ALT} if p.alt else {}})
        }
    }
}

@(private = "file")
Ground :: proc(t: ^Tui, b: byte) {
    p: ^Parser = &t.parser
    alt: Modifiers = {.ALT} if p.alt else {}
    switch {
    case b == 0x1b:
        p.state = .ESCAPE
    case b == '\r':
        TuiPushEvent(t, Key{code = .ENTER, modifiers = alt})
    case b == '\n':
        TuiPushEvent(t, Key{code = .CHARACTER, character = 'j', modifiers = {.CTRL} + alt})     // what Ctrl+J is: a terminal in raw mode sends no other LF
    case b == '\t':
        TuiPushEvent(t, Key{code = .TAB, modifiers = alt})
    case b == 0x7f:
        TuiPushEvent(t, Key{code = .BACKSPACE, modifiers = alt})
    case b == 0x08:
        TuiPushEvent(t, Key{code = .BACKSPACE, modifiers = {.CTRL} + alt})
    case b == 0:
        TuiPushEvent(t, Key{code = .CHARACTER, character = ' ', modifiers = {.CTRL} + alt})
    case b < 0x20:
        TuiPushEvent(t, Key{code = .CHARACTER, character = rune('a' + b - 1), modifiers = {.CTRL} + alt})    // Ctrl+A is 1 ... Ctrl+Z is 26
    case b < 0x80:
        TuiPushEvent(t, Key{code = .CHARACTER, character = rune(b), modifiers = alt})
    case b >= 0xC0:
        p.glyph[0] = b
        p.glyph_count = 1
        p.glyph_need = 2 if b < 0xE0 else (3 if b < 0xF0 else 4)
        p.state = .UTF8
    case:
        TuiPushEvent(t, Key{code = .CHARACTER, character = utf8.RUNE_ERROR})
    }
}

// The bytes of a string until its end (ESC \ or BEL). `ESC _ G i=31 ; OK` answers the query of `TuiQueryTerminal`: the terminal has kitty graphics.
@(private = "file")
Apc :: proc(t: ^Tui, b: byte) {
    p: ^Parser = &t.parser
    if b == 0x1b {
        p.state = .APC_ESCAPE
        return
    }
    if b == 0x07 || (p.state == .APC_ESCAPE && b == '\\') {
        p.state = .GROUND
        reply: string = string(p.apc[:p.apc_length])
        if len(reply) >= 8 && reply[:8] == "Gi=31;OK" {
            t.terminal.kitty_graphics = true
        }
        return
    }
    p.state = .APC
    if p.apc_length < len(p.apc) {
        p.apc[p.apc_length] = b
        p.apc_length += 1
    }
}

// The string of an XTVERSION answer, up to ESC \: `| xterm(388)`.
@(private = "file")
Dcs :: proc(t: ^Tui, b: byte) {
    p: ^Parser = &t.parser
    if b == 0x1b {
        p.state = .DCS_ESCAPE
        return
    }
    if p.state == .DCS_ESCAPE && b == '\\' {
        p.state = .GROUND
        if p.dcs_length > 1 && p.dcs[0] == '|' {
            t.terminal.version_length = min(p.dcs_length - 1, TERMINAL_VERSION_MAX)
            copy(t.terminal.version[:t.terminal.version_length], p.dcs[1:])
        }
        return
    }
    p.state = .DCS
    if p.dcs_length < len(p.dcs) {
        p.dcs[p.dcs_length] = b
        p.dcs_length += 1
    }
}

@(private = "file")
Csi :: proc(t: ^Tui, b: byte) {
    p: ^Parser = &t.parser
    switch {
    case b >= '0' && b <= '9':
        if p.sub_parameter {
            if p.parameter_count == 2 && p.sub_index == 1 {
                p.event = p.event * 10 + int(b - '0')
            }
            return
        }
        if p.parameter_count == 0 {
            p.parameter_count = 1
        }
        if p.parameter_count <= PARAMETERS_MAX {
            index: int = p.parameter_count - 1
            p.parameters[index] = min(p.parameters[index] * 10 + int(b - '0'), 0x10FFFF * 4)
            p.parameter_open = true
        }
    case b == ';':
        if p.parameter_count == 0 {
            p.parameter_count = 1                        // an empty first parameter
        }
        p.parameter_count = min(p.parameter_count + 1, PARAMETERS_MAX + 1)
        p.parameter_open = false
        p.sub_parameter = false
        p.sub_index = 0
    case b == ':':
        p.sub_parameter = true
        p.sub_index += 1                            // kitty: `code:shifted:base` and `modifiers:event`: only the first is used
    case b == '?':
        p.question = true
    case b == '<':
        p.less = true
    case b >= 0x20 && b <= 0x2f:
    case b >= 0x40 && b <= 0x7e:
        p.state = .GROUND
        p.parameter_count = min(p.parameter_count, PARAMETERS_MAX)
        CsiDone(t, b)
    case:
        p.state = .GROUND                                // a control character or garbage in a sequence: drop it
    }
}

@(private = "file")
FunctionKey :: proc(number: int) -> KeyCode {
    switch number {
    case 1, 7:
        return .HOME
    case 2:
        return .INSERT
    case 3:
        return .DELETE
    case 4, 8:
        return .END
    case 5:
        return .PAGE_UP
    case 6:
        return .PAGE_DOWN
    case 11 ..= 15:
        return KeyCode(int(KeyCode.F1) + number - 11)
    case 17 ..= 21:
        return KeyCode(int(KeyCode.F6) + number - 17)
    case 23, 24:
        return KeyCode(int(KeyCode.F11) + number - 23)
    }
    return .NONE
}

// The key a code point of the kitty protocol or modifyOtherKeys is.
@(private = "file")
CodeKey :: proc(code: int, modifiers: Modifiers) -> Key {
    switch code {
    case 13:
        return {code = .ENTER, modifiers = modifiers}
    case 9:
        return {code = .TAB, modifiers = modifiers}
    case 27:
        return {code = .ESCAPE, modifiers = modifiers}
    case 127, 8:
        return {code = .BACKSPACE, modifiers = modifiers}
    case 0x20 ..< 0x110000:
        return {code = .CHARACTER, character = rune(code), modifiers = modifiers}
    }
    return {}
}

@(private = "file")
CsiDone :: proc(t: ^Tui, final: byte) {
    p: ^Parser = &t.parser
    modifiers: Modifiers = ModifiersOf(Parameter(p, 1, 1))
    switch {
    case p.less && (final == 'M' || final == 'm'):
        MouseReport(t, final == 'm')
    case p.question && final == 'u':
        t.terminal.kitty_keyboard = true                 // `ESC [ ? flags u`: the answer of the kitty keyboard protocol
    case p.question && final == 'c':
        // the answer to "what are you" (DA1), `? 62 ; 4 ; 22 c`: 4 is sixel graphics. It is the last answer a terminal gives to our questions.
        for index in 0 ..< p.parameter_count {
            if p.parameters[index] == 4 {
                t.terminal.sixel = true
            }
        }
        t.terminal.answered = true
    case p.question:
    // a reply to a question we did not ask
    case final == 't' && Parameter(p, 0, 0) == 6 && Parameter(p, 1, 0) > 0 && Parameter(p, 2, 0) > 0:
        t.terminal.cell_height, t.terminal.cell_width = Parameter(p, 1, 0), Parameter(p, 2, 0)
    case final == 'A' || final == 'B' || final == 'C' || final == 'D' || final == 'H' || final == 'F':
        codes: string = "ABCDHF"
        keys: [6]KeyCode = {.UP, .DOWN, .RIGHT, .LEFT, .HOME, .END}
        for i in 0 ..< len(codes) {
            if codes[i] == final {
                TuiPushEvent(t, Key{code = keys[i], modifiers = modifiers})
            }
        }
    case final == 'P' || final == 'Q' || final == 'S':
        TuiPushEvent(t, Key{code = KeyCode(int(KeyCode.F1) + int(final == 'Q') + 3 * int(final == 'S')), modifiers = modifiers})
    case final == 'Z':
        TuiPushEvent(t, Key{code = .TAB, modifiers = {.SHIFT}})
    case final == 'I':
        TuiPushEvent(t, Focus{gained = true})
    case final == 'O':
        TuiPushEvent(t, Focus{gained = false})
    case final == '~':
        number: int = Parameter(p, 0, 0)
        switch number {
        case 200:
            p.in_paste = true
            p.paste_length = 0
            p.paste_lost = false
            p.marker = {}
        case 27:
            // modifyOtherKeys: `27 ; modifiers ; code`
            key: Key = CodeKey(Parameter(p, 2, 0), modifiers)
            if key.code != .NONE {
                TuiPushEvent(t, key)
            }
        case:
            if code: KeyCode = FunctionKey(number); code != .NONE {
                TuiPushEvent(t, Key{code = code, modifiers = modifiers})
            }
        }
    case final == 'u':
        if p.event == 3 {
            return                                       // a key that was released
        }
        key: Key = CodeKey(Parameter(p, 0, 0), modifiers)
        if key.code != .NONE {
            TuiPushEvent(t, key)
        }
    }
}

// `ESC [ < button ; x ; y M` (press, motion, wheel) or `m` (release).
@(private = "file")
MouseReport :: proc(t: ^Tui, release: bool) {
    p: ^Parser = &t.parser
    if p.parameter_count < 3 {
        return
    }
    code: int = p.parameters[0]
    mouse: Mouse = {x = max(p.parameters[1] - 1, 0), y = max(p.parameters[2] - 1, 0)}
    if code & 4 != 0 {
        mouse.modifiers += {.SHIFT}
    }
    if code & 8 != 0 {
        mouse.modifiers += {.ALT}
    }
    if code & 16 != 0 {
        mouse.modifiers += {.CTRL}
    }
    buttons: [4]MouseButton = {.LEFT, .MIDDLE, .RIGHT, .NONE}
    switch {
    case code & 64 != 0:
        wheel: [4]MouseKind = {.WHEEL_UP, .WHEEL_DOWN, .WHEEL_LEFT, .WHEEL_RIGHT}
        mouse.kind = wheel[code & 3]
    case code & 32 != 0:
        mouse.button = buttons[code & 3]
        mouse.kind = .DRAG if mouse.button != .NONE else .MOVE
    case:
        mouse.button = buttons[code & 3]
        mouse.kind = .RELEASE if release else .PRESS
    }
    TuiPushEvent(t, mouse)
}

// Inside a bracketed paste: everything is text until the end marker.
TuiParserPaste :: proc(t: ^Tui, b: byte) {
    p: ^Parser = &t.parser
    copy(p.marker[:], p.marker[1:])
    p.marker[len(p.marker) - 1] = b
    if p.paste_length < len(p.paste) {
        p.paste[p.paste_length] = b
        p.paste_length += 1
    } else {
        p.paste_lost = true
    }
    if string(p.marker[:]) == PASTE_END {
        p.in_paste = false
        // the marker is in the buffer unless the paste filled it: then what is there is the start of the text
        length: int = p.paste_length if p.paste_lost else max(p.paste_length - len(PASTE_END), 0)
        p.paste_length = length
        TuiPushEvent(t, Paste{text = string(p.paste[:length]), cut = p.paste_lost})
    }
}

@(test)
ParserTest :: proc(t: ^testing.T) {
    cells: [8]Cell
    output: [64]byte
    events: [64]Event
    paste: [32]byte
    tui: Tui = {
        storage = cells[:],
        output = output[:],
        events = events[:],
    }
    tui.parser.paste = paste[:]
    feed :: proc(tui: ^Tui, text: string) -> int {
        TuiFeedBytes(tui, transmute([]byte)text)
        return tui.event_count
    }
    key :: proc(tui: ^Tui) -> Key {
        event, _ := TuiNextEvent(tui)
        return event.(Key) or_else {}
    }
    // text and control keys
    feed(&tui, "a\r\t\x7f\x01")
    testing.expect_value(t, key(&tui), Key{code = .CHARACTER, character = 'a'})
    testing.expect_value(t, key(&tui), Key{code = .ENTER})
    testing.expect_value(t, key(&tui), Key{code = .TAB})
    testing.expect_value(t, key(&tui), Key{code = .BACKSPACE})
    testing.expect_value(t, key(&tui), Key{code = .CHARACTER, character = 'a', modifiers = {.CTRL}})
    // UTF-8: an accent, a Chinese character, an emoji, and a cut character
    feed(&tui, "é世😀")
    testing.expect_value(t, key(&tui).character, 'é')
    testing.expect_value(t, key(&tui).character, '世')
    testing.expect_value(t, key(&tui).character, '😀')
    feed(&tui, "\xe4\xb8a")
    testing.expect_value(t, key(&tui).character, utf8.RUNE_ERROR)
    testing.expect_value(t, key(&tui).character, 'a')
    // Alt+key, a lone Escape (after the flush), Escape twice
    feed(&tui, "\x1bx")
    testing.expect_value(t, key(&tui), Key{code = .CHARACTER, character = 'x', modifiers = {.ALT}})
    feed(&tui, "\x1b")
    testing.expect_value(t, tui.event_count, 0)
    TuiParserFlush(&tui)
    testing.expect_value(t, key(&tui), Key{code = .ESCAPE})
    feed(&tui, "\x1b\x1bq")
    testing.expect_value(t, key(&tui), Key{code = .ESCAPE})
    testing.expect_value(t, key(&tui), Key{code = .CHARACTER, character = 'q', modifiers = {.ALT}})
    // cursor keys with and without modifiers, SS3, Shift+Tab, Delete, Page keys, F keys
    feed(&tui, "\x1b[A\x1b[1;5D\x1bOH\x1b[Z\x1b[3~\x1b[6~\x1b[15~\x1b[24~\x1bOQ\x1b[1;2P")
    testing.expect_value(t, key(&tui), Key{code = .UP})
    testing.expect_value(t, key(&tui), Key{code = .LEFT, modifiers = {.CTRL}})
    testing.expect_value(t, key(&tui), Key{code = .HOME})
    testing.expect_value(t, key(&tui), Key{code = .TAB, modifiers = {.SHIFT}})
    testing.expect_value(t, key(&tui), Key{code = .DELETE})
    testing.expect_value(t, key(&tui), Key{code = .PAGE_DOWN})
    testing.expect_value(t, key(&tui), Key{code = .F5})
    testing.expect_value(t, key(&tui), Key{code = .F12})
    testing.expect_value(t, key(&tui), Key{code = .F2})
    testing.expect_value(t, key(&tui), Key{code = .F1, modifiers = {.SHIFT}})
    // the kitty protocol and modifyOtherKeys: Shift+Enter, Ctrl+Enter, Ctrl+a, a key released is not an event, a shifted code is taken as its base
    feed(&tui, "\x1b[13;2u\x1b[13;5u\x1b[97;5u\x1b[97;1:3u\x1b[27;2;13~\x1b[97:65;2u")
    testing.expect_value(t, key(&tui), Key{code = .ENTER, modifiers = {.SHIFT}})
    testing.expect_value(t, key(&tui), Key{code = .ENTER, modifiers = {.CTRL}})
    testing.expect_value(t, key(&tui), Key{code = .CHARACTER, character = 'a', modifiers = {.CTRL}})
    testing.expect_value(t, key(&tui), Key{code = .ENTER, modifiers = {.SHIFT}})
    testing.expect_value(t, key(&tui), Key{code = .CHARACTER, character = 'a', modifiers = {.SHIFT}})
    testing.expect_value(t, tui.event_count, 0)
    // the mouse (SGR): press, release, drag, wheel, with Ctrl
    feed(&tui, "\x1b[<0;10;5M\x1b[<0;10;5m\x1b[<34;11;6M\x1b[<64;3;4M\x1b[<16;1;1M\x1b[<35;2;2M")
    next :: proc(tui: ^Tui) -> Mouse {
        event, _ := TuiNextEvent(tui)
        return event.(Mouse) or_else {}
    }
    testing.expect_value(t, next(&tui), Mouse{kind = .PRESS, button = .LEFT, x = 9, y = 4})
    testing.expect_value(t, next(&tui), Mouse{kind = .RELEASE, button = .LEFT, x = 9, y = 4})
    testing.expect_value(t, next(&tui), Mouse{kind = .DRAG, button = .RIGHT, x = 10, y = 5})
    testing.expect_value(t, next(&tui), Mouse{kind = .WHEEL_UP, x = 2, y = 3})
    testing.expect_value(t, next(&tui), Mouse{kind = .PRESS, button = .LEFT, x = 0, y = 0, modifiers = {.CTRL}})
    testing.expect_value(t, next(&tui), Mouse{kind = .MOVE, x = 1, y = 1})
    // focus, a paste (with a sequence-looking text in it), a paste that does not fit
    feed(&tui, "\x1b[I\x1b[O\x1b[200~hi\x1b[A there\x1b[201~x")
    event, _ := TuiNextEvent(&tui)
    testing.expect_value(t, event, Focus{gained = true})
    event, _ = TuiNextEvent(&tui)
    testing.expect_value(t, event, Focus{gained = false})
    event, _ = TuiNextEvent(&tui)
    testing.expect_value(t, event, Paste{text = "hi\x1b[A there"})
    testing.expect_value(t, key(&tui).character, 'x')
    feed(&tui, "\x1b[200~0123456789012345678901234567890123456789\x1b[201~")
    event, _ = TuiNextEvent(&tui)
    long, _ := event.(Paste)
    testing.expect(t, long.cut && len(long.text) == len(paste))
    // an answer to a question, and a sequence with garbage in it, are dropped
    feed(&tui, "\x1b[?62;c\x1b[1;\x01Zk")
    testing.expect_value(t, key(&tui).character, 'Z')
    testing.expect_value(t, key(&tui).character, 'k')
    testing.expect_value(t, tui.event_count, 0)
}
