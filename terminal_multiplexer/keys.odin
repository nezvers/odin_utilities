package mux

import "core:fmt"
import "core:testing"
import "core:unicode/utf8"
import tui "../terminal_ui"

// The bytes a terminal sends for a key (xterm's encoding), what a program in a pane reads: the multiplexer parses the keys of its own terminal
// (`tui`), so they are turned back into bytes for the program. `application_cursor` is DECCKM (`vt.Mode.CURSOR_KEYS`), it changes the arrows, Home and End.
// `extended` is the modifyOtherKeys level of the pane (0: none), `csi_u` the form of it (`extended-keys-format`).
// Returns a slice of `buffer` (at least 16 bytes), empty for a key that has no bytes.
KeyBytes :: proc(key: tui.Key, application_cursor: bool, buffer: []byte, extended: int = 0, csi_u: bool = false) -> []byte {
    assert(len(buffer) >= 16)
    length: int
    put :: proc(buffer: []byte, length: ^int, text: string) {
        copy(buffer[length^:], text)
        length^ += len(text)
    }
    modifier: int = 1 + int(.SHIFT in key.modifiers) + 2 * int(.ALT in key.modifiers) + 4 * int(.CTRL in key.modifiers) + 8 * int(.SUPER in key.modifiers)
    plain: bool = modifier == 1
    arrow :: proc(buffer: []byte, length: ^int, letter: u8, modifier: int, application: bool) {
        switch {
        case modifier != 1:
            text: string = fmt.bprintf(buffer[length^:], "\e[1;%d%c", modifier, letter)
            length^ += len(text)
        case application:
            text: string = fmt.bprintf(buffer[length^:], "\eO%c", letter)
            length^ += len(text)
        case:
            text: string = fmt.bprintf(buffer[length^:], "\e[%c", letter)
            length^ += len(text)
        }
    }
    tilde :: proc(buffer: []byte, length: ^int, number: int, modifier: int) {
        text: string
        if modifier == 1 {
            text = fmt.bprintf(buffer[length^:], "\e[%d~", number)
        } else {
            text = fmt.bprintf(buffer[length^:], "\e[%d;%d~", number, modifier)
        }
        length^ += len(text)
    }
    if code := ExtendedCode(key, extended); code != 0 {
        if csi_u {
            return transmute([]byte)fmt.bprintf(buffer, "\e[%d;%du", code, modifier)
        }
        return transmute([]byte)fmt.bprintf(buffer, "\e[27;%d;%d~", modifier, code)
    }
    switch key.code {
    case .NONE:
    case .CHARACTER:
        character: rune = key.character
        if .ALT in key.modifiers {
            put(buffer, &length, "\e")
        }
        switch {
        case .CTRL in key.modifiers && character >= 'a' && character <= 'z':
            buffer[length] = u8(character - 'a' + 1)
            length += 1
        case .CTRL in key.modifiers && character >= 'A' && character <= 'Z':
            buffer[length] = u8(character - 'A' + 1)
            length += 1
        case .CTRL in key.modifiers && character == ' ':
            buffer[length] = 0
            length += 1
        case .CTRL in key.modifiers && character >= '[' && character <= '_':
            buffer[length] = u8(character - '@')                // Ctrl+[ is Escape, Ctrl+\ is 0x1c ...
            length += 1
        case:
            encoded, width := utf8.encode_rune(character)
            copy(buffer[length:], encoded[:width])
            length += width
        }
    case .ENTER:
        // A console program on Windows gets no Shift+Enter or Ctrl+Enter from here: ConPTY of Windows 10 drops the sequences that name them, and a
        // plain `\r` sends a half written message (amsg, Claude Code). A line feed is what Ctrl+Enter types in a console: a new line there, new
        // line above in PowerShell, nothing in cmd. It never submits. tmux sends `\r`.
        newline: bool = ODIN_OS == .Windows && key.modifiers & {.SHIFT, .CTRL} != {}
        put(buffer, &length, "\e\r" if .ALT in key.modifiers else "\n" if newline else "\r")
    case .TAB:
        put(buffer, &length, "\e[Z" if .SHIFT in key.modifiers else "\t")
    case .BACKSPACE:
        put(buffer, &length, "\e\x7f" if .ALT in key.modifiers else "\x7f")
    case .ESCAPE:
        put(buffer, &length, "\e\e" if .ALT in key.modifiers else "\e")
    case .UP:
        arrow(buffer, &length, 'A', modifier, application_cursor)
    case .DOWN:
        arrow(buffer, &length, 'B', modifier, application_cursor)
    case .RIGHT:
        arrow(buffer, &length, 'C', modifier, application_cursor)
    case .LEFT:
        arrow(buffer, &length, 'D', modifier, application_cursor)
    case .HOME:
        arrow(buffer, &length, 'H', modifier, application_cursor)
    case .END:
        arrow(buffer, &length, 'F', modifier, application_cursor)
    case .INSERT:
        tilde(buffer, &length, 2, modifier)
    case .DELETE:
        tilde(buffer, &length, 3, modifier)
    case .PAGE_UP:
        tilde(buffer, &length, 5, modifier)
    case .PAGE_DOWN:
        tilde(buffer, &length, 6, modifier)
    case .F1, .F2, .F3, .F4:
        letter: u8 = u8('P') + u8(key.code) - u8(tui.KeyCode.F1)
        if plain {
            text: string = fmt.bprintf(buffer[length:], "\eO%c", letter)
            length += len(text)
        } else {
            text: string = fmt.bprintf(buffer[length:], "\e[1;%d%c", modifier, letter)
            length += len(text)
        }
    case .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12:
        numbers: [8]int = {15, 17, 18, 19, 20, 21, 23, 24}
        tilde(buffer, &length, numbers[int(key.code) - int(tui.KeyCode.F5)], modifier)
    }
    return buffer[:length]
}

// The code point to report in the extended form, 0 for a key sent as ever (tmux's `input_key`): at level 2 every modified key that has no form of its
// own for modifiers (Shift alone is part of a character); at level 1 those without an old form, so Ctrl with a letter and Alt stay.
@(private)
ExtendedCode :: proc(key: tui.Key, level: int) -> int {
    if level == 0 || key.modifiers & {.SHIFT, .ALT, .CTRL} == {} {
        return 0
    }
    code: int
    #partial switch key.code {
    case .CHARACTER:
        if key.modifiers & {.ALT, .CTRL} == {} {
            return 0
        }
        code = int(key.character)
    case .ENTER:
        code = 13
    case .TAB:
        code = 9
    case .BACKSPACE:
        code = 127
    case .ESCAPE:
        code = 27
    case:
        return 0
    }
    if level == 1 {
        if key.modifiers & {.ALT, .CTRL} == {.ALT} {
            return 0
        }
        c: rune = key.character
        if key.code == .CHARACTER && .CTRL in key.modifiers && (c == ' ' || c == '/' || (c >= '2' && c <= '8') || (c >= '@' && c <= '~')) {
            return 0
        }
        if key.code == .TAB && key.modifiers & {.ALT, .CTRL} == {} {
            return 0                                     // Shift+Tab is `CSI Z`
        }
    }
    return code
}

@(test)
ExtendedKeyBytesTest :: proc(t: ^testing.T) {
    buffer: [16]byte
    expect :: proc(t: ^testing.T, key: tui.Key, level: int, want: string, buffer: []byte, csi_u := false, loc := #caller_location) {
        got: string = string(KeyBytes(key, false, buffer, level, csi_u))
        testing.expectf(t, got == want, "%v at level %d gives %q, wanted %q", key, level, got, want, loc = loc)
    }
    enter: tui.Key = {code = .ENTER, modifiers = {.CTRL}}
    modified: string = "\n" if ODIN_OS == .Windows else "\r"    // ConPTY has no other way to say it is not a plain Enter
    expect(t, enter, 0, modified, buffer[:])
    expect(t, {code = .ENTER, modifiers = {.SHIFT}}, 0, modified, buffer[:])
    expect(t, {code = .ENTER}, 0, "\r", buffer[:])
    expect(t, enter, 1, "\e[27;5;13~", buffer[:])
    expect(t, enter, 2, "\e[13;5u", buffer[:], true)
    expect(t, {code = .ENTER, modifiers = {.SHIFT}}, 1, "\e[27;2;13~", buffer[:])
    ctrl_c: tui.Key = {code = .CHARACTER, character = 'c', modifiers = {.CTRL}}
    expect(t, ctrl_c, 1, "\x03", buffer[:])
    expect(t, ctrl_c, 2, "\e[27;5;99~", buffer[:])
    alt_x: tui.Key = {code = .CHARACTER, character = 'x', modifiers = {.ALT}}
    expect(t, alt_x, 1, "\ex", buffer[:])
    expect(t, alt_x, 2, "\e[27;3;120~", buffer[:])
    expect(t, {code = .CHARACTER, character = 'A', modifiers = {.SHIFT}}, 2, "A", buffer[:])
    expect(t, {code = .CHARACTER, character = 'a'}, 2, "a", buffer[:])
    expect(t, {code = .TAB, modifiers = {.SHIFT}}, 1, "\e[Z", buffer[:])
    expect(t, {code = .TAB, modifiers = {.SHIFT}}, 2, "\e[27;2;9~", buffer[:])
    expect(t, {code = .UP, modifiers = {.CTRL}}, 2, "\e[1;5A", buffer[:])
}

@(test)
KeyBytesTest :: proc(t: ^testing.T) {
    buffer: [16]byte
    expect :: proc(t: ^testing.T, key: tui.Key, application: bool, want: string, buffer: []byte, loc := #caller_location) {
        testing.expectf(t, string(KeyBytes(key, application, buffer)) == want, "%v gives %q, wanted %q", key, string(KeyBytes(key, application, buffer)), want, loc = loc)
    }
    expect(t, {code = .CHARACTER, character = 'a'}, false, "a", buffer[:])
    expect(t, {code = .CHARACTER, character = 'é'}, false, "é", buffer[:])
    expect(t, {code = .CHARACTER, character = 'c', modifiers = {.CTRL}}, false, "\x03", buffer[:])
    expect(t, {code = .CHARACTER, character = 'x', modifiers = {.ALT}}, false, "\ex", buffer[:])
    expect(t, {code = .CHARACTER, character = ' ', modifiers = {.CTRL}}, false, "\x00", buffer[:])
    expect(t, {code = .ENTER}, false, "\r", buffer[:])
    expect(t, {code = .BACKSPACE}, false, "\x7f", buffer[:])
    expect(t, {code = .TAB, modifiers = {.SHIFT}}, false, "\e[Z", buffer[:])
    expect(t, {code = .UP}, false, "\e[A", buffer[:])
    expect(t, {code = .UP}, true, "\eOA", buffer[:])
    expect(t, {code = .LEFT, modifiers = {.CTRL}}, true, "\e[1;5D", buffer[:])
    expect(t, {code = .HOME}, false, "\e[H", buffer[:])
    expect(t, {code = .DELETE}, false, "\e[3~", buffer[:])
    expect(t, {code = .PAGE_DOWN, modifiers = {.SHIFT}}, false, "\e[6;2~", buffer[:])
    expect(t, {code = .F1}, false, "\eOP", buffer[:])
    expect(t, {code = .F4, modifiers = {.ALT}}, false, "\e[1;3S", buffer[:])
    expect(t, {code = .F5}, false, "\e[15~", buffer[:])
    expect(t, {code = .F12, modifiers = {.CTRL}}, false, "\e[24;5~", buffer[:])
}
