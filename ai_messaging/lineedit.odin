package ai_messaging

import "core:strconv"
import "core:slice"
import "core:testing"
import "core:unicode/utf8"
import unicode "../unicode_data"

// The text a person types, built byte by byte, one message of possibly several lines.
//
// Why this exists: a Linux terminal in line mode keeps at most about 4095 bytes of one line and drops the rest before the program
// reads it, and in line mode Shift+Enter is the same as Enter and a paste is one message per line. The tool switches the terminal
// to hand over every key (`keys`) and this does the editing and the echo. It reads what a terminal sends:
//   Enter (CR)                       sends the message (the whole text, wherever the cursor is)
//   Shift/Ctrl/Alt+Enter, Ctrl+J     a new line (the terminal must report the modifier: kitty keyboard protocol `ESC [ 13 ; 2 u`
//                                    or xterm `ESC [ 27 ; 2 ; 13 ~`, which the tool asks for; Alt+Enter is ESC CR)
//   a `\` before the cursor, Enter   a new line (works in every terminal)
//   ESC [ 200 ~ ... ESC [ 201 ~      a paste (bracketed paste): its line breaks are new lines, not sends
//   Left, Right, Up, Down            the cursor (Up and Down go by line breaks, not by what the terminal wrapped); Up on the first line and
//                                    Down on the last one go through the messages sent before (`history`), the unsent text is kept as the last one
//   Ctrl+Left/Right, Alt+Left/Right  a word; Home, End, Ctrl+A, Ctrl+E: start and end of this line
//   Backspace, Delete, Ctrl+U (to the start of this line), Ctrl+K (to its end), Ctrl+W (the word before), Ctrl+D (Delete; the end on an empty text), Ctrl+C
// Everything that changes the text is redrawn from the change on with escape sequences (move to a column, up or down, wipe to the end of
// the screen), so the echo needs the width of the terminal (`width`) for a text that wrapped. The text is assumed to start at the first column.
// Not done: wide characters count as one column, a tab as one.
// In line mode (`keys` false: a pipe, or a terminal that does its own editing) the bytes are only collected up to the line end.

LineEdit :: struct {
    text: []byte,                // the caller's buffer: the message is built here (a line break is a LF)
    count: int,
    cursor: int,                 // where the next key acts, at the start of a character
    keys: bool,
    width: int,                  // columns of the terminal, 0 when unknown; the caller keeps it current (it changes when the window does)
    too_long: bool,              // bytes were dropped: the message must not be sent
    in_paste: bool,
    after_return: bool,          // in a paste: a CR was just taken, an LF after it is the same line break
    seq: [24]byte,               // the escape sequence being read
    seq_length: int,
    glyph: [4]byte,              // the bytes of a character that has not all arrived: it enters the text whole (a half one on the screen would be cut by the next escape sequence)
    glyph_count: int,
    glyph_need: int,
    out: []byte,                 // the caller's buffer for what to print (keys only): kept for 2 * len(text) + 64 bytes at least per key
    out_length: int,             // grows with every key; the caller prints out[:out_length] and sets it to 0 (before it gets too near len(out))
    history: []byte,             // the caller's buffer for the messages sent: each is [length u32][bytes][length u32], the newest last; the oldest go when it is full
    history_used: int,
    history_count: int,
    history_added: int,          // how many messages were put in (the caller sees a new one by this changing, the count stays when the oldest go)
    draft: []byte,               // the caller's buffer, as long as `text`: the unsent text while an old message is shown
    draft_count: int,
    browsing: int,               // 0: the text is the person's own, k: the k-th newest message is shown
}

LineEditEvent :: enum {
    NONE,
    LINE,                        // `text[:count]` is a message: use it, then LineEditClear
    END,                         // Ctrl+D on an empty text
    INTERRUPT,                   // Ctrl+C reported as a key (the terminal's own signal does not come when it reports keys)
}

LineEditClear :: proc(e: ^LineEdit) {
    e.count = 0
    e.cursor = 0
    e.too_long = false
    e.seq_length = 0
    e.after_return = false
    e.browsing = 0
    e.draft_count = 0
}

@(private = "file")
LineEditU32 :: proc(b: []byte) -> int {
    return int(b[0]) | int(b[1]) << 8 | int(b[2]) << 16 | int(b[3]) << 24
}

// The k-th newest message of the history (1 is the newest).
@(private = "file")
LineEditHistoryEntry :: proc(e: ^LineEdit, k: int) -> []byte {
    end: int = e.history_used
    for _ in 1 ..< k {
        end -= LineEditU32(e.history[end - 4:]) + 8
    }
    length: int = LineEditU32(e.history[end - 4:])
    return e.history[end - 4 - length:end - 4]
}

// A message that was sent goes into the history (not an empty one, nor the same as the one before).
LineEditHistoryAdd :: proc(e: ^LineEdit, text: []byte) {
    size: int = len(text) + 8
    if len(text) == 0 || size > len(e.history) {
        return
    }
    if e.history_count > 0 && string(LineEditHistoryEntry(e, 1)) == string(text) {
        return
    }
    for e.history_used + size > len(e.history) {
        first: int = LineEditU32(e.history) + 8
        copy(e.history, e.history[first:e.history_used])
        e.history_used -= first
        e.history_count -= 1
    }
    length: [4]byte = {byte(len(text)), byte(len(text) >> 8), byte(len(text) >> 16), byte(len(text) >> 24)}
    at: int = e.history_used
    copy(e.history[at:], length[:])
    copy(e.history[at + 4:], text)
    copy(e.history[at + 4 + len(text):], length[:])
    e.history_used += size
    e.history_count += 1
    e.history_added += 1
}

// The last message put in, as it is kept ([length][bytes][length]), for a caller that keeps the history in a file.
LineEditHistoryLastEntry :: proc(e: ^LineEdit) -> []byte {
    if e.history_count == 0 {
        return nil
    }
    return e.history[e.history_used - (len(LineEditHistoryEntry(e, 1)) + 8):e.history_used]
}

// Takes the history of a file (entries as `LineEditHistoryLastEntry` gives them, appended one after the other). What is damaged is not
// taken (the entries before the damage are), and when there is more than the buffer holds the newest are kept.
LineEditHistoryLoad :: proc(e: ^LineEdit, data: []byte) {
    valid: int
    for valid + 8 <= len(data) {
        length: int = LineEditU32(data[valid:])
        end: int = valid + 4 + length + 4
        if length == 0 || end > len(data) || LineEditU32(data[end - 4:]) != length {
            break
        }
        valid = end
    }
    start: int
    for valid - start > len(e.history) {
        start += LineEditU32(data[start:]) + 8
    }
    e.history_used = copy(e.history, data[start:valid])
    e.history_count = 0
    for at := 0; at < e.history_used; at += LineEditU32(e.history[at:]) + 8 {
        e.history_count += 1
    }
}

// Shows an older (step 1) or newer (step -1) message instead of the text; the unsent text comes back after the newest.
@(private = "file")
LineEditBrowse :: proc(e: ^LineEdit, step: int) -> bool {
    target: int = e.browsing + step
    if len(e.history) == 0 || len(e.draft) < len(e.text) || target < 0 || target > e.history_count {
        return false
    }
    if e.browsing == 0 {
        copy(e.draft, e.text[:e.count])
        e.draft_count = e.count
    }
    e.browsing = target
    LineEditReplace(e, 0, e.count, e.draft[:e.draft_count] if target == 0 else LineEditHistoryEntry(e, target))
    return true
}

LineEditPut :: proc(e: ^LineEdit, text: string) {
    for b in transmute([]byte)text {
        if e.out_length < len(e.out) {
            e.out[e.out_length] = b
            e.out_length += 1
        }
    }
}

// Text for the screen: a line break is CR LF.
@(private = "file")
LineEditPutText :: proc(e: ^LineEdit, text: []byte, column: int = 0) {
    column: int = column                                 // a tab is written as the spaces up to the next stop of 8, so it needs the column
    row: int
    for i in 0 ..< len(text) {
        b: byte = text[i]
        if b == '\n' {
            LineEditPut(e, "\r\n")
            column = 0
        } else if b == '\t' {
            spaces: int = LineEditTab(&row, &column, e.width)
            for _ in 0 ..< spaces {
                LineEditPut(e, " ")
            }
        } else {
            if LineEditStarts(b) {
                LineEditCell(&row, &column, rune_of(text[i:]), e.width)
            }
            if e.out_length < len(e.out) {
                e.out[e.out_length] = b
                e.out_length += 1
            }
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
    for i in 0 ..< len(text) {
        b: byte = text[i]
        if b == '\n' {
            row += 1
            column = 0
        } else if b == '\t' {
            LineEditTab(&row, &column, width)
        } else if LineEditStarts(b) {
            LineEditCell(&row, &column, rune_of(text[i:]), width)
        }
    }
    return
}

// The first character of the bytes (one that is still being typed is one cell).
@(private = "file")
rune_of :: proc(bytes: []byte) -> rune {
    r, _ := utf8.decode_rune(bytes)
    return r
}

// One character laid on the screen as a terminal does: a wide one takes two cells, a joining one none, and one that does not fit at the
// end of the row starts the next (the last cell stays empty).
@(private = "file")
LineEditCell :: proc(row: ^int, column: ^int, character: rune, width: int) {
    cells: int = unicode.RuneWidth(character)
    if cells == 0 {
        return
    }
    if width > 0 {
        cells = min(cells, width)
        if column^ == width || column^ + cells > width {
            row^ += 1
            column^ = 0
        }
    }
    column^ += cells
}

// A tab: spaces up to the next stop of 8 (it is echoed as spaces, each wraps like any other character). Returns how many.
@(private = "file")
LineEditTab :: proc(row: ^int, column: ^int, width: int) -> int {
    if width > 0 && column^ == width {
        row^ += 1
        column^ = 0
    }
    count: int = 8 - column^ % 8
    for _ in 0 ..< count {
        LineEditCell(row, column, ' ', width)
    }
    return count
}

// Puts the screen cursor on (row, column) of the text, from a cursor that is on row `from_row`.
@(private = "file")
LineEditMove :: proc(e: ^LineEdit, from_row: int, row: int, column: int) {
    if row > from_row {
        LineEditPutNumber(e, row - from_row, "B")
    } else if row < from_row {
        LineEditPutNumber(e, from_row - row, "A")
    }
    // a filled last column is where the cursor waits: on the last character
    LineEditPutNumber(e, column if e.width > 0 && column == e.width else column + 1, "G")
}

@(private = "file")
LineEditPrevious :: proc(e: ^LineEdit, index: int) -> int {
    i: int = max(index - 1, 0)
    for i > 0 && !LineEditStarts(e.text[i]) {
        i -= 1
    }
    return i
}

@(private = "file")
LineEditNext :: proc(e: ^LineEdit, index: int) -> int {
    i: int = min(index + 1, e.count)
    for i < e.count && !LineEditStarts(e.text[i]) {
        i += 1
    }
    return i
}

@(private = "file")
LineEditLineStart :: proc(e: ^LineEdit, index: int) -> int {
    i: int = index
    for i > 0 && e.text[i - 1] != '\n' {
        i -= 1
    }
    return i
}

@(private = "file")
LineEditLineEnd :: proc(e: ^LineEdit, index: int) -> int {
    i: int = index
    for i < e.count && e.text[i] != '\n' {
        i += 1
    }
    return i
}

@(private = "file")
LineEditSpace :: proc(b: byte) -> bool {
    return b == ' ' || b == '\n'
}

@(private = "file")
LineEditWordBefore :: proc(e: ^LineEdit, index: int) -> int {
    i: int = index
    for i > 0 && LineEditSpace(e.text[i - 1]) {
        i -= 1
    }
    for i > 0 && !LineEditSpace(e.text[i - 1]) {
        i -= 1
    }
    return i
}

@(private = "file")
LineEditWordAfter :: proc(e: ^LineEdit, index: int) -> int {
    i: int = index
    for i < e.count && LineEditSpace(e.text[i]) {
        i += 1
    }
    for i < e.count && !LineEditSpace(e.text[i]) {
        i += 1
    }
    return i
}

// The cursor goes to `index`, nothing else changes.
@(private = "file")
LineEditGo :: proc(e: ^LineEdit, index: int) {
    if index == e.cursor {
        return
    }
    from_row, _ := LineEditPosition(e.text[:e.cursor], e.width)
    row, column := LineEditPosition(e.text[:index], e.width)
    e.cursor = index
    LineEditMove(e, from_row, row, column)
    if e.width > 1 && column == e.width && index == e.count {
        // at the end of a full row the terminal waits to wrap: write the last character again to be in that state, as after typing it
        last: int = LineEditPrevious(e, index)
        switch {
        case e.text[last] == '\t':
            LineEditPut(e, " ")                          // its last space
        case unicode.RuneWidth(rune_of(e.text[last:])) == 2:
            LineEditPutNumber(e, e.width - 1, "G")       // a wide one fills the last two cells
            LineEditPutText(e, e.text[last:index])
        case:
            LineEditPutText(e, e.text[last:index])
        }
    }
}

// The screen after the text changed from `start` on: move there, wipe, write the rest, put the cursor back.
@(private = "file")
LineEditRepaint :: proc(e: ^LineEdit, from_row: int, from: int) {
    start: int = from
    for start > 0 && start < e.count && !LineEditStarts(e.text[start]) {
        start -= 1                                       // inside a character: from its first byte
    }
    row, column := LineEditPosition(e.text[:start], e.width)
    for e.width > 1 && column == e.width && start > 0 {
        // the next character would wrap: wipe from the character before instead, a cursor cannot wait after the last column (a tab that
        // ended there leaves the one before it waiting too)
        start = LineEditPrevious(e, start)
        row, column = LineEditPosition(e.text[:start], e.width)
    }
    LineEditMove(e, from_row, row, column)
    LineEditPut(e, "\x1b[J")
    LineEditPutText(e, e.text[start:e.count], column)
    if e.cursor < e.count {
        end_row, _ := LineEditPosition(e.text[:e.count], e.width)
        cursor_row, cursor_column := LineEditPosition(e.text[:e.cursor], e.width)
        LineEditMove(e, end_row, cursor_row, cursor_column)
    }
}

// Takes the typed text off the screen (into `out`), so that something else can be printed where it was: the cursor goes to where the text
// started, everything from there is wiped. `LineEditShow` puts it back.
LineEditHide :: proc(e: ^LineEdit) {
    row, _ := LineEditPosition(e.text[:e.cursor], e.width)
    if row > 0 {
        LineEditPutNumber(e, row, "A")
    }
    LineEditPut(e, "\r\x1b[J")
}

// Writes the text again, from the start of a line, and the cursor where it was in it.
LineEditShow :: proc(e: ^LineEdit) {
    LineEditPutText(e, e.text[:e.count])
    if e.cursor < e.count {
        end_row, _ := LineEditPosition(e.text[:e.count], e.width)
        cursor_row, cursor_column := LineEditPosition(e.text[:e.cursor], e.width)
        LineEditMove(e, end_row, cursor_row, cursor_column)
    }
}

// Text[a:b] becomes `insert`, the cursor goes after it. Every change of the text is this.
@(private = "file")
LineEditReplace :: proc(e: ^LineEdit, a: int, b: int, insert: []byte) {
    if e.count - (b - a) + len(insert) > len(e.text) {
        e.too_long = true
        return
    }
    appending: bool = a == e.count && b == a && e.cursor == e.count
    from_row: int
    if !appending {
        from_row, _ = LineEditPosition(e.text[:e.cursor], e.width)
    }
    copy(e.text[a + len(insert):], e.text[b:e.count])
    copy(e.text[a:], insert)
    e.count += len(insert) - (b - a)
    e.cursor = a + len(insert)
    if appending {
        column: int
        if slice.contains(insert, '\t') {
            _, column = LineEditPosition(e.text[:a], e.width)
        }
        LineEditPutText(e, insert, column)               // typing at the end needs no redraw
        return
    }
    LineEditRepaint(e, from_row, a)
}

@(private = "file")
LineEditNewline :: proc(e: ^LineEdit) {
    LineEditReplace(e, e.cursor, e.cursor, []byte{'\n'})
}

@(private = "file")
LineEditType :: proc(e: ^LineEdit, b: byte) {
    LineEditReplace(e, e.cursor, e.cursor, []byte{b})
}

// A byte of a character that is more than one: it is typed when the last one has come. A stray or cut one is dropped.
@(private = "file")
LineEditGlyph :: proc(e: ^LineEdit, b: byte) {
    if b >= 0xC0 {
        e.glyph[0] = b
        e.glyph_count = 1
        e.glyph_need = 2 if b < 0xE0 else (3 if b < 0xF0 else 4)
        return
    }
    if e.glyph_count == 0 {
        return
    }
    e.glyph[e.glyph_count] = b
    e.glyph_count += 1
    if e.glyph_count == e.glyph_need {
        e.glyph_count = 0
        LineEditReplace(e, e.cursor, e.cursor, e.glyph[:e.glyph_need])
    }
}

// Enter: sends, except after a `\` that is taken for a line break.
@(private = "file")
LineEditEnter :: proc(e: ^LineEdit) -> LineEditEvent {
    if e.cursor > 0 && e.text[e.cursor - 1] == '\\' {
        LineEditReplace(e, e.cursor - 1, e.cursor, []byte{'\n'})
        return .NONE
    }
    LineEditGo(e, e.count)
    LineEditPut(e, "\r\n")
    if !e.too_long {
        LineEditHistoryAdd(e, e.text[:e.count])
    }
    return .LINE
}

// A line up or down: the same character column, as far as the other line goes.
@(private = "file")
LineEditVertical :: proc(e: ^LineEdit, up: bool) {
    start: int = LineEditLineStart(e, e.cursor)
    if up && start == 0 && LineEditBrowse(e, 1) || !up && LineEditLineEnd(e, e.cursor) >= e.count && LineEditBrowse(e, -1) {
        return
    }
    _, column := LineEditPosition(e.text[start:e.cursor], 0)            // in cells, not characters: a wide character or a tab is more than one
    other: int
    end: int
    if up {
        if start == 0 {
            return
        }
        other = LineEditLineStart(e, start - 1)
        end = start - 1
    } else {
        end = LineEditLineEnd(e, e.cursor)
        if end >= e.count {
            return
        }
        other = end + 1
        end = LineEditLineEnd(e, other)
    }
    // as far along the other line as the same column allows (never past it: a character that would cross it stays right of the cursor)
    target: int = other
    for target < end {
        next: int = LineEditNext(e, target)
        _, reached := LineEditPosition(e.text[other:next], 0)
        if reached > column {
            break
        }
        target = next
    }
    LineEditGo(e, min(target, end))
}

// A key with Ctrl, by its letter (a control byte arrives as the same).
@(private = "file")
LineEditControl :: proc(e: ^LineEdit, letter: byte) -> LineEditEvent {
    switch letter {
    case 'c':
        return .INTERRUPT
    case 'd':
        if e.count == 0 {
            return .END
        }
        LineEditReplace(e, e.cursor, LineEditNext(e, e.cursor), nil)
    case 'a':
        LineEditGo(e, LineEditLineStart(e, e.cursor))
    case 'e':
        LineEditGo(e, LineEditLineEnd(e, e.cursor))
    case 'b':
        LineEditGo(e, LineEditPrevious(e, e.cursor))
    case 'f':
        LineEditGo(e, LineEditNext(e, e.cursor))
    case 'j':
        LineEditNewline(e)
    case 'k':
        end: int = LineEditLineEnd(e, e.cursor)
        LineEditReplace(e, e.cursor, end + 1 if end == e.cursor && end < e.count else end, nil)
    case 'u':
        start: int = LineEditLineStart(e, e.cursor)
        LineEditReplace(e, start - 1 if start == e.cursor && start > 0 else start, e.cursor, nil)
    case 'w':
        start: int = LineEditWordBefore(e, e.cursor)
        LineEditReplace(e, LineEditPrevious(e, e.cursor) if start == e.cursor else start, e.cursor, nil)
    }
    return .NONE
}

// A cursor key: final is A up, B down, C right, D left, H home, F end; `flags` are the modifiers (alt 2, ctrl 4: a word at a time).
@(private = "file")
LineEditArrow :: proc(e: ^LineEdit, final: byte, flags: int) {
    word: bool = flags & 6 != 0
    switch final {
    case 'A':
        LineEditVertical(e, true)
    case 'B':
        LineEditVertical(e, false)
    case 'C':
        LineEditGo(e, LineEditWordAfter(e, e.cursor) if word else LineEditNext(e, e.cursor))
    case 'D':
        LineEditGo(e, LineEditWordBefore(e, e.cursor) if word else LineEditPrevious(e, e.cursor))
    case 'H':
        LineEditGo(e, LineEditLineStart(e, e.cursor))
    case 'F':
        LineEditGo(e, LineEditLineEnd(e, e.cursor))
    }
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
        if code >= 'A' && code <= 'Z' {
            return LineEditControl(e, byte(code - 'A' + 'a'))
        }
        if code >= 'a' && code <= 'z' {
            return LineEditControl(e, byte(code))
        }
    case code == 127 || code == 8:
        LineEditReplace(e, LineEditPrevious(e, e.cursor), e.cursor, nil)
    case code >= 32 && flags & 2 == 0:
        encoded, length := utf8.encode_rune(rune(code))
        for i in 0 ..< length {
            LineEditType(e, encoded[i])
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
        case 3:
            LineEditReplace(e, e.cursor, LineEditNext(e, e.cursor), nil)
        case 1, 7:
            LineEditArrow(e, 'H', 0)
        case 4, 8:
            LineEditArrow(e, 'F', 0)
        }
    case 'u':
        return LineEditModified(e, numbers[0], numbers[1])
    case 'A', 'B', 'C', 'D', 'H', 'F':
        LineEditArrow(e, final, max(numbers[1], 1) - 1)
    }
    return .NONE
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
    case 0x7f, 0x08:
        LineEditReplace(e, LineEditPrevious(e, e.cursor), e.cursor, nil)
    case 0x1b:
        e.seq[0] = b
        e.seq_length = 1
    case '\t':
        LineEditType(e, b)
    case 1 ..< 0x1b:
        if !e.in_paste {
            return LineEditControl(e, b - 1 + 'a')       // Ctrl+A is 1 ... Ctrl+Z is 26
        }
    case 0 ..< 0x20:
    case 0x80 ..= 0xff:
        LineEditGlyph(e, b)
    case:
        LineEditType(e, b)
    }
    return .NONE
}

LineEditByte :: proc(e: ^LineEdit, b: byte) -> LineEditEvent {
    if !e.keys {
        switch b {
        case '\n':
            return .LINE
        case '\r':
        case:
            if e.count < len(e.text) {
                e.text[e.count] = b
                e.count += 1
            } else {
                e.too_long = true
            }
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
        case 'b':
            e.seq_length = 0                             // Alt+Left on some terminals
            LineEditArrow(e, 'D', 2)
        case 'f':
            e.seq_length = 0
            LineEditArrow(e, 'C', 2)
        case:
            e.seq_length = 0                             // Alt and a key: the key
            return LineEditPlain(e, b)
        }
        return .NONE
    }
    if e.seq[1] == 'O' {
        e.seq_length = 0                                 // application mode: ESC O and the key (an arrow, Home, End, F1..F4)
        LineEditArrow(e, b, 0)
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

// Up and Down keep the column on the screen: a wide character is two, a tab up to the next stop of 8.
@(test)
LineEditColumnTest :: proc(t: ^testing.T) {
    buffer: [128]byte
    screen: [1024]byte
    e: LineEdit = {text = buffer[:], out = screen[:], keys = true}
    feed :: proc(e: ^LineEdit, text: string) {
        for b in transmute([]byte)text {
            LineEditByte(e, b)
        }
        e.out_length = 0
    }
    feed(&e, "ab世c\\\rabcd")                            // two lines (a backslash and Enter), the cursor at the end of "abcd": column 4
    testing.expect_value(t, string(e.text[:e.count]), "ab世c\nabcd")
    feed(&e, "\x1b[A")
    testing.expect_value(t, e.cursor, 5)                 // after the wide character (column 4), not after the "c" (the fourth character)
    feed(&e, "\x1b[B")
    testing.expect_value(t, e.cursor, e.count)           // down again: column 4 of "abcd" is its end
}

@(test)
LineEditTest :: proc(t: ^testing.T) {
    buffer: [64]byte
    screen: [4096]byte
    e: LineEdit = {text = buffer[:], out = screen[:], keys = true}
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
    // what was printed since the last call
    shown :: proc(e: ^LineEdit) -> string {
        text: string = string(e.out[:e.out_length])
        e.out_length = 0
        return text
    }
    typed :: proc(e: ^LineEdit) -> string {
        return string(e.text[:e.count])
    }

    // typing, a wrong letter taken back, then Enter
    testing.expect_value(t, feed(&e, "helx\x7flo\r"), LineEditEvent.LINE)
    testing.expect_value(t, typed(&e), "hello")
    LineEditClear(&e)

    // a character of two bytes goes whole, and the screen is told once
    feed(&e, "a\xc3\xa4")
    shown(&e)
    LineEditByte(&e, 0x7f)
    testing.expect_value(t, typed(&e), "a")
    testing.expect_value(t, shown(&e), "\x1b[2G\x1b[J")
    LineEditClear(&e)

    // Shift+Enter (kitty and xterm forms), Ctrl+J, Alt+Enter and a backslash make a new line; plain Enter sends
    feed(&e, "a\x1b[13;2ub\x1b[27;2;13~c\nd\x1b\re\\\r")
    testing.expect_value(t, typed(&e), "a\nb\nc\nd\ne\n")
    testing.expect_value(t, feed(&e, "f\r"), LineEditEvent.LINE)
    testing.expect_value(t, typed(&e), "a\nb\nc\nd\ne\nf")
    LineEditClear(&e)
    testing.expect_value(t, feed(&e, "x\x1b[13u"), LineEditEvent.LINE)
    LineEditClear(&e)

    // a paste keeps its line breaks, CR LF counted once, and does not send
    feed(&e, "\x1b[200~one\r\ntwo\nthree\r\x1b[201~")
    testing.expect_value(t, typed(&e), "one\ntwo\nthree\n")
    testing.expect(t, !e.in_paste)
    LineEditClear(&e)

    // Ctrl+U takes this line up to the cursor, Ctrl+W a word
    feed(&e, "first\\\rone two  ")
    LineEditByte(&e, 0x17)
    testing.expect_value(t, typed(&e), "first\none ")
    shown(&e)
    LineEditByte(&e, 0x15)
    testing.expect_value(t, typed(&e), "first\n")
    testing.expect_value(t, shown(&e), "\x1b[1G\x1b[J")
    LineEditByte(&e, 0x15)
    testing.expect_value(t, typed(&e), "first")
    testing.expect_value(t, shown(&e), "\x1b[1A\x1b[6G\x1b[J")
    LineEditClear(&e)

    // Ctrl+C and Ctrl+D as reported keys
    feed(&e, "x")
    testing.expect_value(t, feed(&e, "\x1b[100;5u"), LineEditEvent.NONE)   // Ctrl+D with text deletes forward: nothing there
    testing.expect_value(t, feed(&e, "\x1b[99;5u"), LineEditEvent.INTERRUPT)
    LineEditClear(&e)
    testing.expect_value(t, feed(&e, "\x04"), LineEditEvent.END)
    LineEditClear(&e)

    // the cursor: back two characters, a letter goes in the middle and the rest is written again
    feed(&e, "abc")
    shown(&e)
    feed(&e, "\x1b[D\x1b[D")
    testing.expect_value(t, shown(&e), "\x1b[3G\x1b[2G")
    feed(&e, "X")
    testing.expect_value(t, typed(&e), "aXbc")
    testing.expect_value(t, shown(&e), "\x1b[2G\x1b[JXbc\x1b[3G")
    // Delete takes the character under the cursor, Backspace the one before
    feed(&e, "\x1b[3~")
    testing.expect_value(t, typed(&e), "aXc")
    feed(&e, "\x7f")
    testing.expect_value(t, typed(&e), "ac")
    // Home, End, Right, and Enter sends everything from where the cursor is
    feed(&e, "\x1b[H\x1b[F\x1b[H\x1b[C")
    testing.expect_value(t, e.cursor, 1)
    feed(&e, "\x1bOF")
    testing.expect_value(t, e.cursor, 2)
    feed(&e, "\x01")
    testing.expect_value(t, e.cursor, 0)
    testing.expect_value(t, feed(&e, "\r"), LineEditEvent.LINE)
    testing.expect_value(t, typed(&e), "ac")
    testing.expect_value(t, e.cursor, 2)
    LineEditClear(&e)

    // words and lines: Ctrl+Left, Alt+b, Ctrl+K, and Up and Down by the character column
    feed(&e, "one two three\x1b[1;5D")
    testing.expect_value(t, e.cursor, 8)
    feed(&e, "\x1bb")
    testing.expect_value(t, e.cursor, 4)
    feed(&e, "\x0b")
    testing.expect_value(t, typed(&e), "one ")
    feed(&e, "\x1b[F\x1b[13;2uab\x1b[13;2ucdef")
    testing.expect_value(t, typed(&e), "one \nab\ncdef")
    feed(&e, "\x1b[A")
    testing.expect_value(t, e.cursor, 7)                 // end of "ab", the line is shorter
    feed(&e, "\x1b[A")
    testing.expect_value(t, e.cursor, 2)                 // column 2 of "one "
    feed(&e, "\x1b[B\x1b[B")
    testing.expect_value(t, e.cursor, 10)                // down from column 2 of line 1 to the end of "ab" (7) and on to column 2 of "cdef"
    LineEditClear(&e)

    // the messages sent before: Up goes back through them, Down forward and ends with the text that was not sent
    history: [256]byte
    draft: [64]byte
    h: LineEdit = {text = buffer[:], out = screen[:], keys = true, history = history[:], draft = draft[:]}
    testing.expect_value(t, feed(&h, "one\r"), LineEditEvent.LINE)
    LineEditClear(&h)
    testing.expect_value(t, feed(&h, "two\r"), LineEditEvent.LINE)
    LineEditClear(&h)
    feed(&h, "two\r")                                    // the same again is kept once
    LineEditClear(&h)
    testing.expect_value(t, h.history_count, 2)
    feed(&h, "dr\x1b[A")
    testing.expect_value(t, typed(&h), "two")
    feed(&h, "\x1b[A")
    testing.expect_value(t, typed(&h), "one")
    feed(&h, "\x1b[A")
    testing.expect_value(t, typed(&h), "one")
    feed(&h, "\x1b[B")
    testing.expect_value(t, typed(&h), "two")
    feed(&h, "\x1b[B")
    testing.expect_value(t, typed(&h), "dr")
    feed(&h, "\x1b[B")
    testing.expect_value(t, typed(&h), "dr")
    // the oldest go when the buffer is full
    LineEditClear(&h)
    for i in 0 ..< 40 {
        text: [2]byte = {'a' + byte(i % 26), 'a' + byte(i / 26)}
        LineEditHistoryAdd(&h, text[:])
    }
    testing.expect(t, h.history_count < 40 && h.history_count > 10)
    testing.expect_value(t, string(LineEditHistoryEntry(&h, 1)), "nb")

    // a history kept in a file: the entries one after the other, loaded again (a cut or damaged end is left out, a file too big for the buffer gives its newest)
    file: [dynamic]byte
    file.allocator = context.temp_allocator
    saved: LineEdit = {history = history[:]}
    saved_add: LineEdit
    saved_buffer: [256]byte
    saved_add = {history = saved_buffer[:]}
    for word in ([]string{"first", "second", "third"}) {
        LineEditHistoryAdd(&saved_add, transmute([]byte)word)
        append(&file, ..LineEditHistoryLastEntry(&saved_add))
    }
    LineEditHistoryLoad(&saved, file[:])
    testing.expect_value(t, saved.history_count, 3)
    testing.expect_value(t, string(LineEditHistoryEntry(&saved, 1)), "third")
    testing.expect_value(t, string(LineEditHistoryEntry(&saved, 3)), "first")
    append(&file, 9, 0, 0, 0, 'x')                       // a write that was cut
    LineEditHistoryLoad(&saved, file[:])
    testing.expect_value(t, saved.history_count, 3)
    small: [32]byte
    little: LineEdit = {history = small[:]}              // holds two of the three (13 + 14 bytes)
    LineEditHistoryLoad(&little, file[:])
    testing.expect_value(t, little.history_count, 2)
    testing.expect_value(t, string(LineEditHistoryEntry(&little, 1)), "third")
    testing.expect_value(t, string(LineEditHistoryEntry(&little, 2)), "second")

    // a text that wrapped: taking the character in the first column of the second row back goes up
    e.width = 10
    feed(&e, "abcdefghijk")
    shown(&e)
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
    plain: LineEdit = {text = buffer[:], out = screen[:]}
    testing.expect_value(t, feed(&plain, "ab\r\n"), LineEditEvent.LINE)
    testing.expect_value(t, typed(&plain), "ab")
    testing.expect_value(t, plain.out_length, 0)
}

// A small terminal for the test below: the escape sequences the echo uses (up, down, column, wipe to the end of the screen), the wrap that
// waits for the next character, CR and LF.
@(private = "file")
ScreenSim :: struct {
    cells: [80][16]rune,                                 // a wide character is in its first cell, rune(1) marks its second
    partial: [4]byte,                                    // the bytes of a character that is not all there yet
    partial_count: int,
    width: int,
    row: int,
    column: int,
    pending: bool,
}

@(private = "file")
ScreenSimFeed :: proc(s: ^ScreenSim, bytes: []byte) {
    i: int
    for i < len(bytes) {
        b: byte = bytes[i]
        i += 1
        switch {
        case b == 0x1b:
            i += 1                                       // the [
            number: int
            for i < len(bytes) && bytes[i] >= '0' && bytes[i] <= '9' {
                number = number * 10 + int(bytes[i] - '0')
                i += 1
            }
            final: byte = bytes[i]
            i += 1
            s.pending = false
            switch final {
            case 'A':
                s.row -= number
            case 'B':
                s.row += number
            case 'G':
                s.column = number - 1
            case 'J':
                for c in s.column ..< s.width {
                    s.cells[s.row][c] = 0
                }
                for r in s.row + 1 ..< len(s.cells) {
                    s.cells[r] = {}
                }
            }
        case b == '\r':
            s.column = 0
            s.pending = false
        case b == '\n':
            s.row += 1
        case:
            s.partial[s.partial_count] = b
            s.partial_count += 1
            if !utf8.full_rune(s.partial[:s.partial_count]) {
                continue
            }
            character, _ := utf8.decode_rune(s.partial[:s.partial_count])
            s.partial_count = 0
            cells: int = unicode.RuneWidth(character)
            if cells == 0 {
                continue
            }
            if s.pending || s.column + cells > s.width {
                s.row += 1                               // a wide character that does not fit leaves the last cell empty
                s.column = 0
                s.pending = false
            }
            s.cells[s.row][s.column] = character
            if cells == 2 {
                s.cells[s.row][s.column + 1] = 1
            }
            s.column += cells
            if s.column >= s.width {
                s.column = s.width - 1
                s.pending = true
            }
        }
    }
}

// Random typing and editing at random places: the screen the echo leaves is the text laid out as a terminal does, the cursor is where it is.
@(test)
LineEditScreenTest :: proc(t: ^testing.T) {
    text: [160]byte
    screen: [8192]byte
    history: [256]byte
    draft: [160]byte
    keys: []string = {"a", "b", "c", " ", "d", "e", "\x7f", "\x7f", "\x1b[3~", "\x1b[D", "\x1b[D", "\x1b[C", "\x1b[H", "\x1b[F", "\x1b[A", "\x1b[B",
        "\x1b[13;2u", "\x0b", "\x15", "\x17", "\x1b[1;5D", "\x1b[1;5C", "f", "g", " ", "\t", "\t", "é", "世", "世", "😀"}
    for width, round in 3 ..= 12 {
        seed: u32 = 20261209 + u32(round) * 7919
        e: LineEdit = {text = text[:], out = screen[:], keys = true, width = width, history = history[:], draft = draft[:]}
        for old in ([]string{"short", "a longer message than the line", "two\nlines", "x"}) {
            LineEditHistoryAdd(&e, transmute([]byte)old)
        }
        sim: ScreenSim = {width = width}
        for step in 0 ..< 1500 {
            seed = seed * 1664525 + 1013904223
            key: string = keys[int(seed >> 16) % len(keys)]
            if e.count > 60 && key != "\x7f" {
                key = "\x15"                             // keep the text on the 80 rows of the simulated screen
            }
            for b in transmute([]byte)key {
                LineEditByte(&e, b)
            }
            ScreenSimFeed(&sim, e.out[:e.out_length])
            e.out_length = 0
            if (seed >> 12) % 9 == 0 {
                // something else is printed meanwhile: the text goes off the screen and comes back the same
                before: ScreenSim = sim
                LineEditHide(&e)
                ScreenSimFeed(&sim, e.out[:e.out_length])
                e.out_length = 0
                blank: ScreenSim = {width = width}
                testing.expectf(t, sim.cells == blank.cells && sim.row == 0 && sim.column == 0, "width %d step %d: the text is still on the screen after Hide", width, step)
                LineEditShow(&e)
                ScreenSimFeed(&sim, e.out[:e.out_length])
                e.out_length = 0
                testing.expectf(t, sim.cells == before.cells && sim.row == before.row && sim.column == before.column && sim.pending == before.pending,
                    "width %d step %d: Show does not bring back what Hide took (text %q, cursor %d)", width, step, string(e.text[:e.count]), e.cursor)
            }
            // what the screen must show
            want: ScreenSim = {width = width}
            row, column: int
            place :: proc(want: ^ScreenSim, row: ^int, column: ^int, character: rune, width: int) {
                cells: int = unicode.RuneWidth(character)
                if column^ == width || column^ + cells > width {
                    row^ += 1
                    column^ = 0
                }
                want.cells[row^][column^] = character
                if cells == 2 {
                    want.cells[row^][column^ + 1] = 1
                }
                column^ += cells
            }
            for character in string(e.text[:e.count]) {
                switch character {
                case '\n':
                    row += 1
                    column = 0
                case '\t':
                    if column == width {
                        row += 1
                        column = 0
                    }
                    spaces: int = 8 - column % 8
                    for _ in 0 ..< spaces {
                        place(&want, &row, &column, ' ', width)
                    }
                case:
                    place(&want, &row, &column, character, width)
                }
            }
            cursor_row, cursor_column := LineEditPosition(e.text[:e.cursor], width)
            cursor_column = min(cursor_column, width - 1)
            if sim.cells != want.cells || sim.row != cursor_row || sim.column != cursor_column {
                testing.expectf(t, false, "width %d step %d key %q: text %q, cursor %d: screen differs (cursor %d,%d want %d,%d)", width, step, key, string(e.text[:e.count]), e.cursor, sim.row, sim.column, cursor_row, cursor_column)
                break
            }
        }
    }
}
