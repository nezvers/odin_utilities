package main

import "core:os"
import "core:sys/windows"
import "core:testing"
import "core:unicode/utf8"

// The console reads what is printed as UTF-8 (the question box, other languages in answers), not as the system's old code page.
ConsoleUtf8 :: proc() {
    windows.SetConsoleOutputCP(.UTF8)
}

@(private = "file")
input: windows.HANDLE
@(private = "file")
output: windows.HANDLE
@(private = "file")
saved_input: windows.DWORD
@(private = "file")
saved_output: windows.DWORD
@(private = "file")
changed: bool
@(private = "file")
high_surrogate: u16

ENABLE_EXTENDED_FLAGS :: windows.DWORD(0x80)     // keeps the console's quick edit (mouse selection and right click paste) as it is

// The console's line mode takes Shift+Enter for Enter and a paste for many messages, so amsg reads the key events itself
// (ConsoleRead turns them into what a terminal sends; ai.LineEdit does the rest). Returns false (nothing changed) when stdin or stdout is no console.
ConsoleKeys :: proc() -> bool {
    input = windows.GetStdHandle(windows.STD_INPUT_HANDLE)
    output = windows.GetStdHandle(windows.STD_OUTPUT_HANDLE)
    if !windows.GetConsoleMode(input, &saved_input) || !windows.GetConsoleMode(output, &saved_output) {
        return false
    }
    mode: windows.DWORD = (saved_input & ~(windows.ENABLE_LINE_INPUT | windows.ENABLE_ECHO_INPUT)) | windows.ENABLE_PROCESSED_INPUT | ENABLE_EXTENDED_FLAGS
    if !windows.SetConsoleMode(input, mode) {
        return false
    }
    // the echo moves the cursor and wipes with escape sequences
    if !windows.SetConsoleMode(output, saved_output | windows.ENABLE_VIRTUAL_TERMINAL_PROCESSING) {
        windows.SetConsoleMode(input, saved_input)
        return false
    }
    changed = true
    windows.SetConsoleCtrlHandler(ConsoleCtrl, true)
    return true
}

ConsoleRestore :: proc() {
    if changed {
        changed = false
        windows.SetConsoleMode(input, saved_input)
        windows.SetConsoleMode(output, saved_output)
    }
}

// Ctrl+C, Ctrl+Break and a closed window end the program: the console is given back first (it keeps its mode after the program ends).
@(private = "file")
ConsoleCtrl :: proc "system" (kind: windows.DWORD) -> windows.BOOL {
    windows.SetConsoleMode(input, saved_input)
    windows.SetConsoleMode(output, saved_output)
    return false
}

// What the keyboard sent, as a terminal would send it (see ai.LineEdit). Waits for at least one byte.
ConsoleRead :: proc(buffer: []byte, keys: bool) -> (length: int, ok: bool) {
    if !keys {
        count, error := os.read(os.stdin, buffer)
        return count, error == nil && count > 0
    }
    records: [128]windows.INPUT_RECORD
    behind: [64]windows.INPUT_RECORD
    for {
        read: windows.DWORD
        if !windows.ReadConsoleInputW(input, &records[0], len(records), &read) {
            return 0, false
        }
        // a key press that waits behind these tells that a Return in them is part of a paste
        peeked: windows.DWORD
        more: bool
        if windows.PeekConsoleInputW(input, &behind[0], len(behind), &peeked) {
            more = KeyPressed(behind[:peeked])
        }
        count: int = ConsoleKeyBytes(records[:read], more, buffer)
        if count > 0 {
            return count, true
        }
    }
}

@(private = "file")
KeyPressed :: proc(records: []windows.INPUT_RECORD) -> bool {
    for record in records {
        if record.EventType == .KEY_EVENT && bool(record.Event.KeyEvent.bKeyDown) {
            return true
        }
    }
    return false
}

// Key events into bytes: text as UTF-8, Enter as CR, a line break (Shift, Ctrl or Alt with Enter, or a Return that has more keys behind it,
// which is a paste) as LF, Backspace as DEL, the cursor keys as escape sequences; other keys without text (F keys) are left out. Ctrl+letter arrives as its control code.
// `more`: a key press waits after these records.
ConsoleKeyBytes :: proc(records: []windows.INPUT_RECORD, more: bool, out: []byte) -> int {
    length: int
    for record, i in records {
        if record.EventType != .KEY_EVENT || length + 16 > len(out) {
            continue
        }
        key: windows.KEY_EVENT_RECORD = record.Event.KeyEvent
        if !key.bKeyDown {
            continue
        }
        state: windows.Control_Key_State = key.dwControlKeyState
        shift: bool = .SHIFT_PRESSED in state
        ctrl: bool = .LEFT_CTRL_PRESSED in state || .RIGHT_CTRL_PRESSED in state
        alt: bool = .LEFT_ALT_PRESSED in state || .RIGHT_ALT_PRESSED in state
        text: [4]byte
        size: int
        switch key.wVirtualKeyCode {
        case windows.VK_RETURN:
            behind: bool = more || KeyPressed(records[i + 1:])
            text[0] = '\n' if shift || ctrl || alt || behind else '\r'
            size = 1
        case windows.VK_BACK:
            text[0] = 0x17 if ctrl else 0x7f
            size = 1
        case windows.VK_ESCAPE:
        case windows.VK_LEFT, windows.VK_RIGHT, windows.VK_UP, windows.VK_DOWN, windows.VK_HOME, windows.VK_END, windows.VK_DELETE:
            // as a terminal sends them: ESC [ final, with the modifier as `1 ; 2 + alt + ctrl`, Delete as ESC [ 3 ~
            finals: [4]byte = {'D', 'A', 'C', 'B'}
            sequence: [8]byte = {0x1b, '[', 0, 0, 0, 0, 0, 0}
            used: int = 2
            if key.wVirtualKeyCode == windows.VK_DELETE {
                sequence[2] = '3'
                sequence[3] = '~'
                used = 4
            } else {
                if ctrl || alt {
                    sequence[2] = '1'
                    sequence[3] = ';'
                    sequence[4] = '3' if !ctrl else '5'
                    used = 5
                }
                sequence[used] = 'H' if key.wVirtualKeyCode == windows.VK_HOME else 'F' if key.wVirtualKeyCode == windows.VK_END else finals[key.wVirtualKeyCode - windows.VK_LEFT]
                used += 1
            }
            for b in sequence[:used] {
                out[length] = b
                length += 1
            }
            continue
        case:
            unit: u16 = u16(key.uChar.UnicodeChar)
            code: rune = rune(unit)
            switch {
            case unit == 0:
                continue
            case unit >= 0xD800 && unit < 0xDC00:
                high_surrogate = unit
                continue
            case unit >= 0xDC00 && unit < 0xE000:
                if high_surrogate == 0 {
                    continue
                }
                code = 0x10000 + (rune(high_surrogate) - 0xD800) << 10 + (rune(unit) - 0xDC00)
                high_surrogate = 0
            }
            encoded, width := utf8.encode_rune(code)
            text = encoded
            size = width
        }
        for _ in 0 ..< min(max(int(key.wRepeatCount), 1), 4) {
            for b in text[:size] {
                out[length] = b
                length += 1
            }
        }
    }
    return length
}

@(test)
ConsoleKeyBytesTest :: proc(t: ^testing.T) {
    press :: proc(vk: windows.WORD, char: u16, state: windows.Control_Key_State = {}) -> windows.INPUT_RECORD {
        record: windows.INPUT_RECORD
        record.EventType = .KEY_EVENT
        record.Event.KeyEvent = {bKeyDown = true, wRepeatCount = 1, wVirtualKeyCode = vk, uChar = {UnicodeChar = windows.WCHAR(char)}, dwControlKeyState = state}
        return record
    }
    out: [64]byte
    // typed text, then Enter: CR sends
    records: []windows.INPUT_RECORD = {press(0x48, 'h'), press(0x49, 'i'), press(windows.VK_RETURN, 13)}
    testing.expect_value(t, string(out[:ConsoleKeyBytes(records, false, out[:])]), "hi\r")
    // Shift+Enter, Ctrl+Enter: a new line
    records = {press(windows.VK_RETURN, 13, {.SHIFT_PRESSED}), press(windows.VK_RETURN, 13, {.LEFT_CTRL_PRESSED})}
    testing.expect_value(t, string(out[:ConsoleKeyBytes(records, false, out[:])]), "\n\n")
    // a paste: the Return with keys after it is a new line, the last one sends
    records = {press(0x41, 'a'), press(windows.VK_RETURN, 13), press(0x42, 'b'), press(windows.VK_RETURN, 13)}
    testing.expect_value(t, string(out[:ConsoleKeyBytes(records, false, out[:])]), "a\nb\r")
    // keys behind the batch make its last Return a paste too
    testing.expect_value(t, string(out[:ConsoleKeyBytes(records[3:], true, out[:])]), "\n")
    // Backspace is DEL, a letter with a diaeresis is two bytes, a pair of surrogates one character of four
    records = {press(windows.VK_BACK, 8), press(0x41, 0xE4)}
    testing.expect_value(t, string(out[:ConsoleKeyBytes(records, false, out[:])]), "\x7f\xc3\xa4")
    // the cursor keys as a terminal sends them
    records = {press(windows.VK_LEFT, 0), press(windows.VK_UP, 0), press(windows.VK_HOME, 0), press(windows.VK_DELETE, 0), press(windows.VK_RIGHT, 0, {.LEFT_CTRL_PRESSED})}
    testing.expect_value(t, string(out[:ConsoleKeyBytes(records, false, out[:])]), "\x1b[D\x1b[A\x1b[H\x1b[3~\x1b[1;5C")
    records = {press(0, 0xD83D), press(0, 0xDE00)}
    testing.expect_value(t, string(out[:ConsoleKeyBytes(records, false, out[:])]), "\xf0\x9f\x98\x80")
}
