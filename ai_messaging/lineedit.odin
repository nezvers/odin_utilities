package ai_messaging

import "core:strconv"
import "core:testing"
import "core:unicode/utf8"

// The text a person types, built byte by byte, one message of possibly several lines.
//
// Why this exists: a Linux terminal in line mode keeps at most about 4095 bytes of one line and drops the rest before the program
// reads it, and in line mode Shift+Enter is the same as Enter and a paste is one message per line. The tool switches the terminal
// to hand over every key (`keys`) and this does the editing and the echo. It reads what a terminal sends:
//   Enter (CR)                       sends the message
//   Shift/Ctrl/Alt+Enter, Ctrl+J     a new line (the terminal must report the modifier: kitty keyboard protocol `ESC [ 13 ; 2 u`
//                                    or xterm `ESC [ 27 ; 2 ; 13 ~`, which the tool asks for; Alt+Enter is ESC CR)
//   a `\` at the end, then Enter     a new line (works in every terminal)
//   ESC [ 200 ~ ... ESC [ 201 ~      a paste (bracketed paste): its line breaks are new lines, not sends
//   Backspace, Ctrl+U (this line), Ctrl+W (a word), Ctrl+D (end, on an empty text), Ctrl+C
// Not done: moving the cursor inside the text (the arrow keys, Home, End are taken and ignored), wide characters count as one column.
// In line mode (`keys` false: a pipe, or a terminal that does its own editing) the bytes are only collected up to the line end.

LineEdit :: struct {
    text: []byte,                // the caller's buffer: the message is built here (a line break is a LF)
    count: int,
    keys: bool,
    width: int,                  // columns of the terminal, 0 when unknown; the caller keeps it current (it changes when the window does)
    too_long: bool,              // bytes were dropped: the message must not be sent
    in_paste: bool,
    after_return: bool,          // in a paste: a CR was just taken, an LF after it is the same line break
    seq: [24]byte,               // the escape sequence being read
    seq_length: int,
    out: [96]byte,               // what to print for the last byte (keys only)
    out_length: int,
}

LineEditEvent :: enum {
    NONE,
    LINE,                        // `text[:count]` is a message: use it, then LineEditClear
    END,                         // Ctrl+D on an empty text
    INTERRUPT,                   // Ctrl+C reported as a key (the terminal's own signal does not come when it reports keys)
}

LineEditClear :: proc(e: ^LineEdit) {
    e.count = 0
    e.too_long = false
    e.seq_length = 0
    e.after_return = false
}

LineEditPut :: proc(e: ^LineEdit, text: string) {
    for b in transmute([]byte)text {
        if e.out_length < len(e.out) {
            e.out[e.out_length] = b
            e.out_length += 1
        }
    }
}

@(private = "file")
LineEditPutNumber :: proc(e: ^LineEdit, number: int, final: string) {
    digits: [20]byte
    LineEditPut(e, "\x1b[")
    LineEditPut(e, strconv.write_int(digits[:], i64(number), 10))
    LineEditPut(e, final)
}

// A byte that starts a character (not the 10xxxxxx continuation of a UTF-8 one).
@(private = "file")
LineEditStarts :: proc(b: byte) -> bool {
    return b & 0xC0 != 0x80
}

// Where the cursor is after `text`: rows below the first and the column (`width` when the last column was just filled, as a terminal does:
// it wraps only when the next character comes).
LineEditPosition :: proc(text: []byte, width: int) -> (row: int, column: int) {
    for b in text {
        if b == '\n' {
            row += 1
            column = 0
        } else if LineEditStarts(b) {
            if width > 0 && column == width {
                row += 1
                column = 0
            }
            column += 1
        }
    }
    return
}

// After the text got shorter (from `old` bytes): move back and wipe what is no longer there. Needs the width for a text that wrapped.
@(private = "file")
LineEditRedraw :: proc(e: ^LineEdit, old: int) {
    if e.count == old {
        return
    }
    row_old, _ := LineEditPosition(e.text[:old], e.width)
    row, column := LineEditPosition(e.text[:e.count], e.width)
    if row_old > row {
        LineEditPutNumber(e, row_old - row, "A")
    }
    pending: bool = e.width > 1 && column == e.width && e.count > 0     // the last column is filled: the character there is printed again after the wipe
    LineEditPutNumber(e, column if pending else column + 1, "G")
    LineEditPut(e, "\x1b[J")
    if pending {
        start: int = e.count - 1
        for start > 0 && !LineEditStarts(e.text[start]) {
            start -= 1
        }
        LineEditPut(e, string(e.text[start:e.count]))
    }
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

@(private = "file")
LineEditPop :: proc(e: ^LineEdit) {
    for e.count > 0 {
        e.count -= 1
        if LineEditStarts(e.text[e.count]) {
            break
        }
    }
}

@(private = "file")
LineEditText :: proc(e: ^LineEdit, b: byte) {
    if LineEditAppend(e, b) {
        LineEditPut(e, string([]byte{b}))
    }
}

@(private = "file")
LineEditNewline :: proc(e: ^LineEdit) {
    if LineEditAppend(e, '\n') {
        LineEditPut(e, "\r\n")
    }
}

@(private = "file")
LineEditBackspace :: proc(e: ^LineEdit) {
    old: int = e.count
    LineEditPop(e)
    LineEditRedraw(e, old)
}

// Ctrl+U: this line only (back to the last line break); at the start of a line it takes the break away.
@(private = "file")
LineEditClearLine :: proc(e: ^LineEdit) {
    old: int = e.count
    if e.count > 0 && e.text[e.count - 1] == '\n' {
        e.count -= 1
    } else {
        for e.count > 0 && e.text[e.count - 1] != '\n' {
            e.count -= 1
        }
    }
    LineEditRedraw(e, old)
}

@(private = "file")
LineEditWord :: proc(e: ^LineEdit) {
    old: int = e.count
    for e.count > 0 && e.text[e.count - 1] == ' ' {
        e.count -= 1
    }
    for e.count > 0 && e.text[e.count - 1] != ' ' && e.text[e.count - 1] != '\n' {
        e.count -= 1
    }
    if e.count == old && e.count > 0 {
        e.count -= 1                                     // a line break alone
    }
    LineEditRedraw(e, old)
}

// Enter: sends, except after a `\` that is taken for a line break.
@(private = "file")
LineEditEnter :: proc(e: ^LineEdit) -> LineEditEvent {
    if e.count > 0 && e.text[e.count - 1] == '\\' {
        old: int = e.count
        e.count -= 1
        LineEditRedraw(e, old)
        LineEditNewline(e)
        return .NONE
    }
    LineEditPut(e, "\r\n")
    return .LINE
}

@(private = "file")
LineEditEnd :: proc(e: ^LineEdit) -> LineEditEvent {
    return .END if e.count == 0 else .NONE
}

// A key that came with modifiers (kitty `ESC [ code ; mods u`, xterm `ESC [ 27 ; mods ; code ~`); mods is 1 + shift 1, alt 2, ctrl 4.
@(private = "file")
LineEditModified :: proc(e: ^LineEdit, code: int, mods: int) -> LineEditEvent {
    flags: int = max(mods, 1) - 1
    switch {
    case code == 13:
        if flags == 0 {
            return LineEditEnter(e)
        }
        LineEditNewline(e)
    case flags & 4 != 0:
        switch code {
        case 'c', 'C':
            return .INTERRUPT
        case 'd', 'D':
            return LineEditEnd(e)
        case 'u', 'U':
            LineEditClearLine(e)
        case 'w', 'W':
            LineEditWord(e)
        case 'j', 'J':
            LineEditNewline(e)
        }
    case code == 127 || code == 8:
        LineEditBackspace(e)
    case code >= 32 && flags & 2 == 0:
        encoded, length := utf8.encode_rune(rune(code))
        for i in 0 ..< length {
            LineEditText(e, encoded[i])
        }
    }
    return .NONE
}

// An escape sequence is complete: ESC [ params final.
@(private = "file")
LineEditSequence :: proc(e: ^LineEdit) -> LineEditEvent {
    numbers: [4]int
    index: int
    in_sub: bool
    final: byte = e.seq[e.seq_length - 1]
    for b in e.seq[2:e.seq_length - 1] {
        switch {
        case b == ';':
            index += 1
            in_sub = false
        case b == ':':
            in_sub = true
        case b >= '0' && b <= '9':
            if index < len(numbers) && !in_sub {
                numbers[index] = numbers[index] * 10 + int(b - '0')
            }
        }
    }
    switch final {
    case '~':
        switch numbers[0] {
        case 200:
            e.in_paste = true
        case 201:
            e.in_paste = false
            e.after_return = false
        case 27:
            return LineEditModified(e, numbers[2], numbers[1])
        }
    case 'u':
        return LineEditModified(e, numbers[0], numbers[1])
    }
    return .NONE                                         // the arrow keys, Home, End, Delete ...: no cursor movement yet
}

// One byte that is not part of an escape sequence.
@(private = "file")
LineEditPlain :: proc(e: ^LineEdit, b: byte) -> LineEditEvent {
    return_before: bool = e.after_return
    e.after_return = false
    switch b {
    case '\r':
        if e.in_paste {
            e.after_return = true
            LineEditNewline(e)
            return .NONE
        }
        return LineEditEnter(e)
    case '\n':
        if !(e.in_paste && return_before) {
            LineEditNewline(e)                           // Ctrl+J, or the LF of a pasted CR LF
        }
    case 0x03:
        return .INTERRUPT
    case 0x04:
        return LineEditEnd(e)
    case 0x7f, 0x08:
        LineEditBackspace(e)
    case 0x15:
        LineEditClearLine(e)
    case 0x17:
        LineEditWord(e)
    case 0x1b:
        e.seq[0] = b
        e.seq_length = 1
    case '\t':
        LineEditText(e, b)
    case 0 ..< 0x20:
    case:
        LineEditText(e, b)
    }
    return .NONE
}

LineEditByte :: proc(e: ^LineEdit, b: byte) -> LineEditEvent {
    e.out_length = 0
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
    if e.seq_length == 0 {
        return LineEditPlain(e, b)
    }
    if e.seq_length == 1 {
        switch b {
        case '[', 'O':
            e.seq[1] = b
            e.seq_length = 2
        case '\r', '\n':
            e.seq_length = 0                             // Alt+Enter
            LineEditNewline(e)
        case:
            e.seq_length = 0                             // Alt and a key: the key
            return LineEditPlain(e, b)
        }
        return .NONE
    }
    if e.seq[1] == 'O' {
        e.seq_length = 0                                 // one more byte: F1..F4 or an arrow in application mode
        return .NONE
    }
    if e.seq_length == len(e.seq) {
        e.seq_length = 0                                 // too long to be a key: start again
        return .NONE
    }
    e.seq[e.seq_length] = b
    e.seq_length += 1
    if b >= 0x40 && b <= 0x7e {
        defer e.seq_length = 0
        return LineEditSequence(e)
    }
    return .NONE
}

@(test)
LineEditTest :: proc(t: ^testing.T) {
    buffer: [64]byte
    e: LineEdit = {text = buffer[:], keys = true}
    feed :: proc(e: ^LineEdit, text: string) -> LineEditEvent {
        result: LineEditEvent
        for b in transmute([]byte)text {
            result = LineEditByte(e, b)
            if result != .NONE {
                break
            }
        }
        return result
    }
    shown :: proc(e: ^LineEdit) -> string {
        return string(e.out[:e.out_length])
    }

    // typing, a wrong letter taken back, then Enter
    testing.expect_value(t, feed(&e, "helx\x7flo\r"), LineEditEvent.LINE)
    testing.expect_value(t, string(e.text[:e.count]), "hello")
    LineEditClear(&e)

    // a character of two bytes goes whole, and the screen is told once
    feed(&e, "a\xc3\xa4")
    LineEditByte(&e, 0x7f)
    testing.expect_value(t, string(e.text[:e.count]), "a")
    testing.expect_value(t, shown(&e), "\x1b[2G\x1b[J")
    LineEditClear(&e)

    // Shift+Enter (kitty and xterm forms), Ctrl+J, Alt+Enter and a backslash make a new line; plain Enter sends
    feed(&e, "a\x1b[13;2ub\x1b[27;2;13~c\nd\x1b\re\\\r")
    testing.expect_value(t, string(e.text[:e.count]), "a\nb\nc\nd\ne\n")
    testing.expect_value(t, feed(&e, "f\r"), LineEditEvent.LINE)
    testing.expect_value(t, string(e.text[:e.count]), "a\nb\nc\nd\ne\nf")
    LineEditClear(&e)
    testing.expect_value(t, feed(&e, "x\x1b[13u"), LineEditEvent.LINE)
    LineEditClear(&e)

    // a paste keeps its line breaks, CR LF counted once, and does not send
    feed(&e, "\x1b[200~one\r\ntwo\nthree\r\x1b[201~")
    testing.expect_value(t, string(e.text[:e.count]), "one\ntwo\nthree\n")
    testing.expect(t, !e.in_paste)
    LineEditClear(&e)

    // Ctrl+U takes this line, Ctrl+W a word
    feed(&e, "first\\\rone two  ")
    LineEditByte(&e, 0x17)
    testing.expect_value(t, string(e.text[:e.count]), "first\none ")
    LineEditByte(&e, 0x15)
    testing.expect_value(t, string(e.text[:e.count]), "first\n")
    testing.expect_value(t, shown(&e), "\x1b[1G\x1b[J")
    LineEditByte(&e, 0x15)
    testing.expect_value(t, string(e.text[:e.count]), "first")
    testing.expect_value(t, shown(&e), "\x1b[1A\x1b[6G\x1b[J")
    LineEditClear(&e)

    // the keys that are taken and ignored; Ctrl+C and Ctrl+D as reported keys
    feed(&e, "\x1b[A\x1bOB\x1b[1;5Cx\x1b[3~")
    testing.expect_value(t, string(e.text[:e.count]), "x")
    testing.expect_value(t, feed(&e, "\x1b[100;5u"), LineEditEvent.NONE)
    testing.expect_value(t, feed(&e, "\x1b[99;5u"), LineEditEvent.INTERRUPT)
    LineEditClear(&e)
    testing.expect_value(t, feed(&e, "\x04"), LineEditEvent.END)
    LineEditClear(&e)

    // a text that wrapped: taking the character in the first column of the second row back goes up
    e.width = 10
    feed(&e, "abcdefghijk")
    LineEditByte(&e, 0x7f)
    testing.expect_value(t, shown(&e), "\x1b[1A\x1b[10G\x1b[Jj")
    LineEditByte(&e, 0x7f)
    testing.expect_value(t, shown(&e), "\x1b[10G\x1b[J")
    LineEditClear(&e)
    e.width = 0

    // a message that does not fit is marked, not cut quietly
    feed(&e, "0123456789012345678901234567890123456789012345678901234567890123456789")
    testing.expect(t, e.too_long)
    testing.expect_value(t, e.count, 64)
    LineEditClear(&e)

    // a terminal that edits itself: bytes are only collected, a CR is no line end
    plain: LineEdit = {text = buffer[:]}
    testing.expect_value(t, feed(&plain, "ab\r\n"), LineEditEvent.LINE)
    testing.expect_value(t, string(plain.text[:plain.count]), "ab")
    testing.expect_value(t, plain.out_length, 0)
}
