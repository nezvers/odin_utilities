package ai_messaging

import "core:testing"

// The line a person types, built byte by byte.
//
// Why: a Linux terminal in line mode keeps at most about 4095 bytes of one line and drops the rest before the program reads it.
// The tool can switch the terminal to hand over every key at once (`keys`), and then this does what the terminal did:
// echo, backspace, Ctrl-U, Ctrl-W. In line mode (`keys` false: a pipe, Windows, a terminal that does the editing) the bytes are only collected.

LineEdit :: struct {
    text: []byte,                // the caller's buffer: the line is built here
    count: int,
    keys: bool,
    too_long: bool,              // bytes were dropped: the line must not be sent
    escape: int,                 // 0: none, 1: after Esc, 2: inside an Esc [ sequence
    echo: [4]byte,               // print this after the last byte (keys only)
    echo_length: int,
    erase: int,                  // wipe this many characters from the screen first (keys only)
}

LineEditEvent :: enum {
    NONE,
    LINE,                        // `text[:count]` is a whole line: use it, then LineEditClear
    END,                         // Ctrl-D on an empty line
}

LineEditClear :: proc(e: ^LineEdit) {
    e.count = 0
    e.too_long = false
    e.escape = 0
}

// A byte that starts a character (not the 10xxxxxx continuation of a UTF-8 one).
@(private = "file")
LineEditStarts :: proc(b: byte) -> bool {
    return b & 0xC0 != 0x80
}

// Takes the last character off the line; returns false when there is none.
@(private = "file")
LineEditRemoveCharacter :: proc(e: ^LineEdit) -> bool {
    if e.count == 0 {
        return false
    }
    for e.count > 0 {
        e.count -= 1
        if LineEditStarts(e.text[e.count]) {
            break
        }
    }
    e.erase += 1
    return true
}

LineEditByte :: proc(e: ^LineEdit, b: byte) -> LineEditEvent {
    e.echo_length = 0
    e.erase = 0
    if !e.keys {
        switch b {
        case '\n':
            return .LINE
        case '\r':
        case:
            LineEditAppend(e, b)
        }
        return .NONE
    }
    if e.escape == 1 {
        // a key such as an arrow sends Esc [ A: it is no text
        e.escape = 2 if b == '[' || b == 'O' else 0
        return .NONE
    }
    if e.escape == 2 {
        if b >= 0x40 && b <= 0x7e {
            e.escape = 0
        }
        return .NONE
    }
    switch b {
    case '\n', '\r':
        e.echo[0] = '\n'
        e.echo_length = 1
        return .LINE
    case 0x04:
        return .END if e.count == 0 else .NONE
    case 0x7f, 0x08:
        LineEditRemoveCharacter(e)
    case 0x15:
        for LineEditRemoveCharacter(e) {
        }
    case 0x17:
        for e.count > 0 && e.text[e.count - 1] == ' ' {
            LineEditRemoveCharacter(e)
        }
        for e.count > 0 && e.text[e.count - 1] != ' ' {
            LineEditRemoveCharacter(e)
        }
    case 0x1b:
        e.escape = 1
    case '\t':
        if LineEditAppend(e, b) {
            e.echo[0] = b
            e.echo_length = 1
        }
    case 0 ..< 0x20:
    case:
        if LineEditAppend(e, b) {
            e.echo[0] = b
            e.echo_length = 1
        }
    }
    return .NONE
}

@(private = "file")
LineEditAppend :: proc(e: ^LineEdit, b: byte) -> bool {
    if e.count == len(e.text) {
        e.too_long = true
        return false
    }
    e.text[e.count] = b
    e.count += 1
    return true
}

@(test)
LineEditTest :: proc(t: ^testing.T) {
    buffer: [32]byte
    e: LineEdit = {text = buffer[:], keys = true}
    feed :: proc(e: ^LineEdit, text: string) -> LineEditEvent {
        result: LineEditEvent
        for b in transmute([]byte)text {
            result = LineEditByte(e, b)
        }
        return result
    }

    // typing, a wrong letter taken back, then Enter
    testing.expect_value(t, feed(&e, "helx\x7flo\r"), LineEditEvent.LINE)
    testing.expect_value(t, string(e.text[:e.count]), "hello")
    LineEditClear(&e)

    // a character of two bytes goes whole, and the screen is told once
    feed(&e, "a\xc3\xa4")
    LineEditByte(&e, 0x7f)
    testing.expect_value(t, string(e.text[:e.count]), "a")
    testing.expect_value(t, e.erase, 1)
    LineEditClear(&e)

    // Ctrl-W takes a word, Ctrl-U the line
    feed(&e, "one two  ")
    LineEditByte(&e, 0x17)
    testing.expect_value(t, string(e.text[:e.count]), "one ")
    LineEditByte(&e, 0x15)
    testing.expect_value(t, e.count, 0)
    testing.expect_value(t, e.erase, 4)

    // an arrow key is not text; Ctrl-D ends only an empty line
    feed(&e, "\x1b[A\x1bOBx")
    testing.expect_value(t, string(e.text[:e.count]), "x")
    testing.expect_value(t, LineEditByte(&e, 0x04), LineEditEvent.NONE)
    LineEditClear(&e)
    testing.expect_value(t, LineEditByte(&e, 0x04), LineEditEvent.END)

    // a line that does not fit is marked, not cut quietly
    LineEditClear(&e)
    feed(&e, "0123456789012345678901234567890123456789")
    testing.expect(t, e.too_long)
    testing.expect_value(t, e.count, 32)

    // a terminal that edits itself: bytes are only collected, a CR is no line end
    plain: LineEdit = {text = buffer[:]}
    testing.expect_value(t, feed(&plain, "ab\r\n"), LineEditEvent.LINE)
    testing.expect_value(t, string(plain.text[:plain.count]), "ab")
    testing.expect_value(t, plain.echo_length, 0)
}
