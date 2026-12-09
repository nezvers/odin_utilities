package widgets

import "core:testing"
import "core:unicode/utf8"
import tui ".."

// The editing core that `TextInput` and `TextArea` share: the text in a buffer of the caller, the caret and the selection, word movement,
// the key bindings of a text field, clipboard, and undo with its history in a second buffer of the caller.
//
// Memory: `buffer` holds the text (UTF-8), the caller sizes it; an edit that does not fit is cut at a character (a paste) or refused (and
// `full` says so until the next frame). `history.storage` holds the undo and redo steps; it may be empty (no undo). Older steps are dropped
// when it is full, and a single step bigger than all of it is not kept (the history is cleared then, so undo never lands on the wrong text).
// A step is a change (where, what was removed, what was inserted), not a copy of the text, so a long text costs little per step.

// Edits of one group in a row are one undo step: a word typed, a run of Backspaces.
EditGroup :: enum u8 {
    NONE,                                                // always starts a step of its own
    TYPING,
    DELETING_BACK,
    DELETING_FORWARD,
}

// What happens to the text that is put in: kept as it is, made fit one line (newline and tab become a space, other control characters go),
// or made fit several (CR LF and CR become a newline, tab four spaces, other control characters go).
EditMode :: enum u8 {
    RAW,
    SINGLE_LINE,
    MULTI_LINE,
}

EditHistory :: struct {
    storage: []u8,                                       // the caller's memory for the steps
    used: int,                                           // the steps lie in storage[:used]; the ones past `top` can be redone
    top: int,
    group: EditGroup,                                    // the kind of the last edit, which the next one may continue
}

Edit :: struct {
    buffer: []u8,                                        // the text lives in buffer[:length]
    length: int,
    cursor: int,                                         // byte offset, on a character boundary
    anchor: int,                                         // the other end of the selection, valid while `selecting`
    selecting: bool,
    scroll: int,                                         // first visible cell (a row in a TextArea)
    goal: int,                                           // TextArea: the column that Up and Down aim for
    goal_set: bool,
    full: bool,                                          // an edit did not (completely) fit this frame
    history: EditHistory,
}

// Takes the caller's memory. `history` may be empty: there is no undo then.
EditInit :: proc(e: ^Edit, buffer: []u8, history: []u8) {
    e^ = {buffer = buffer, history = {storage = history}}
}

EditText :: proc(e: ^Edit) -> string {
    return string(e.buffer[:e.length])
}

// Replaces the text, puts the caret at its end, drops the selection and the history. False (nothing changes) when it does not fit.
EditSet :: proc(e: ^Edit, text: string) -> bool {
    if len(text) > len(e.buffer) {
        e.full = true
        return false
    }
    copy(e.buffer, text)
    e.length = len(text)
    e.cursor = e.length
    e.selecting = false
    e.scroll = 0
    e.goal_set = false
    EditClearHistory(e)
    return true
}

// The selected bytes [from, to); `ok` is false without a selection (both are the caret then).
EditRange :: proc(e: ^Edit) -> (from: int, to: int, ok: bool) {
    if !e.selecting || e.anchor == e.cursor {
        return e.cursor, e.cursor, false
    }
    anchor: int = clamp(e.anchor, 0, e.length)
    return min(anchor, e.cursor), max(anchor, e.cursor), true
}

EditSelection :: proc(e: ^Edit) -> string {
    from, to, ok := EditRange(e)
    return string(e.buffer[from:to]) if ok else ""
}

EditSelectAll :: proc(e: ^Edit) {
    e.anchor = 0
    e.cursor = e.length
    e.selecting = true
    e.history.group = .NONE
}

// Moves the caret; `extend` keeps (or starts) a selection from where it was.
EditMove :: proc(e: ^Edit, to: int, extend: bool) {
    if extend {
        if !e.selecting {
            e.anchor = e.cursor
            e.selecting = true
        }
    } else {
        e.selecting = false
    }
    e.cursor = clamp(to, 0, e.length)
    e.history.group = .NONE
}

EditNext :: proc(e: ^Edit, at: int) -> int {
    if at >= e.length {
        return e.length
    }
    bytes, _ := TextCluster(EditText(e)[at:])
    return at + max(bytes, 1)
}

EditPrevious :: proc(e: ^Edit, at: int) -> int {
    return TextClusterBefore(EditText(e), at)
}

// Start of the word before `at` (blanks first), like readline.
EditWordStart :: proc(text: string, at: int) -> int {
    index: int = at
    for index > 0 && EditBlank(text[index - 1]) {
        index -= 1
    }
    for index > 0 && !EditBlank(text[index - 1]) {
        index -= 1
    }
    return index
}

EditWordEnd :: proc(text: string, at: int) -> int {
    index: int = at
    for index < len(text) && EditBlank(text[index]) {
        index += 1
    }
    for index < len(text) && !EditBlank(text[index]) {
        index += 1
    }
    return index
}

@(private)
EditBlank :: proc(b: u8) -> bool {
    return b == ' ' || b == '\n' || b == '\t'
}

// ---- changing the text ----------------------------------------------------------------------------------------------------------------------------------------

// What `source` becomes under `mode`, at most `limit` bytes of it: written into `into` (nil: only counted). Returns the bytes of the result
// and how many bytes of `source` were used; the rest did not fit.
@(private)
EditClean :: proc(into: []u8, source: string, mode: EditMode, limit: int) -> (count: int, used: int) {
    put :: proc(into: []u8, count: ^int, limit: int, data: string) -> bool {
        if count^ + len(data) > limit {
            return false
        }
        if into != nil {
            copy(into[count^:], data)
        }
        count^ += len(data)
        return true
    }
    if mode == .RAW {
        length: int = min(len(source), limit)
        // do not cut a character in half
        for length > 0 && length < len(source) && !utf8.rune_start(source[length]) {
            length -= 1
        }
        if into != nil {
            copy(into, source[:length])
        }
        return length, length
    }
    index: int
    for index < len(source) {
        character, size := utf8.decode_rune_in_string(source[index:])
        step: int = size
        text: string
        encoded: [4]u8
        switch {
        case character == '\r':
            if mode == .MULTI_LINE {
                text = "\n"
            }
            if index + 1 < len(source) && source[index + 1] == '\n' {
                step += 1                                // CR LF is one line break
                if mode == .SINGLE_LINE {
                    text = " "
                }
            }
        case character == '\n':
            text = "\n" if mode == .MULTI_LINE else " "
        case character == '\t':
            text = "    " if mode == .MULTI_LINE else " "
        case character < 0x20 || character == 0x7f:
        case:
            written: int
            encoded, written = utf8.encode_rune(character)
            text = string(encoded[:written])
        }
        if !put(into, &count, limit, text) {
            return count, index
        }
        index += step
    }
    return count, index
}

// Replaces bytes [from, to) with `source` cleaned by `mode` and puts the caret behind it. The part of `source` that does not fit is left out
// (and `full` is set). False when nothing changed. One undo step, unless it continues the last edit's `group`.
EditApply :: proc(e: ^Edit, from: int, to: int, source: string, mode: EditMode = .RAW, group: EditGroup = .NONE) -> bool {
    assert(0 <= from && from <= to && to <= e.length)
    removed: int = to - from
    room: int = len(e.buffer) - (e.length - removed)
    count, used := EditClean(nil, source, mode, room)
    if used < len(source) {
        e.full = true
    }
    if removed == 0 && count == 0 {
        return false
    }
    record: int = EditHistoryBegin(e, from, to, count, group)
    tail: int = e.length - to
    copy(e.buffer[from + count:from + count + tail], e.buffer[to:e.length])
    EditClean(e.buffer[from:from + count], source[:used], mode, count)
    e.length += count - removed
    e.cursor = from + count
    e.selecting = false
    EditHistoryEnd(e, record, from, count, group)
    return true
}

// Inserts at the caret, over the selection if there is one.
EditInsert :: proc(e: ^Edit, text: string, mode: EditMode = .RAW, group: EditGroup = .NONE) -> bool {
    from, to, _ := EditRange(e)
    return EditApply(e, from, to, text, mode, group)
}

EditDelete :: proc(e: ^Edit, from: int, to: int, group: EditGroup = .NONE) -> bool {
    if from >= to {
        return false
    }
    return EditApply(e, from, to, "", .RAW, group)
}

// A typed character: a word goes into one undo step with the spaces after it, the next word starts another.
EditType :: proc(e: ^Edit, text: string) -> bool {
    if _, _, has := EditRange(e); has {
        return EditInsert(e, text)
    }
    if text != " " && e.cursor > 0 && e.buffer[e.cursor - 1] == ' ' {
        e.history.group = .NONE
    }
    return EditInsert(e, text, .RAW, .TYPING)
}

// ---- undo -----------------------------------------------------------------------------------------------------------------------------------------------------------------

// A step in the history storage: header, the removed bytes, the inserted bytes, the total size (so the steps can be walked backwards).
@(private)
EditRecord :: struct {
    at, removed, inserted: i32,
    cursor_before, anchor_before, cursor_after: i32,
    selecting_before: bool,
}

@(private)
EDIT_HEADER :: size_of(EditRecord)
@(private)
EDIT_FOOTER :: size_of(i32)

@(private)
EditRecordRead :: proc(h: ^EditHistory, offset: int) -> (record: EditRecord) {
    copy(([^]u8)(&record)[:EDIT_HEADER], h.storage[offset:offset + EDIT_HEADER])
    return
}

@(private)
EditRecordWrite :: proc(h: ^EditHistory, offset: int, record: EditRecord) {
    value: EditRecord = record
    copy(h.storage[offset:offset + EDIT_HEADER], ([^]u8)(&value)[:EDIT_HEADER])
}

@(private)
EditFooterRead :: proc(h: ^EditHistory, end: int) -> int {
    value: i32
    copy(([^]u8)(&value)[:EDIT_FOOTER], h.storage[end - EDIT_FOOTER:end])
    return int(value)
}

@(private)
EditFooterWrite :: proc(h: ^EditHistory, end: int, size: int) {
    value: i32 = i32(size)
    copy(h.storage[end - EDIT_FOOTER:end], ([^]u8)(&value)[:EDIT_FOOTER])
}

@(private)
EditRecordSize :: proc(record: EditRecord) -> int {
    return EDIT_HEADER + int(record.removed) + int(record.inserted) + EDIT_FOOTER
}

// Drops the oldest steps until `extra` more bytes fit. `keep_last` stops before the newest one. Returns the bytes dropped, -1 when it
// still does not fit.
@(private)
EditHistoryRoom :: proc(h: ^EditHistory, extra: int, keep_last: bool) -> int {
    dropped: int
    for h.used + extra - dropped > len(h.storage) {
        if h.used - dropped == 0 {
            return -1
        }
        first: EditRecord = EditRecordRead(h, 0)
        size: int = EditRecordSize(first)
        if keep_last && size == h.used - dropped {
            return -1
        }
        copy(h.storage[:h.used - size], h.storage[size:h.used])
        h.used -= size
        h.top = h.used
        dropped += size
    }
    return dropped
}

@(private)
EditHistoryClear :: proc(h: ^EditHistory) {
    h.used = 0
    h.top = 0
    h.group = .NONE
}

EditClearHistory :: proc(e: ^Edit) {
    EditHistoryClear(&e.history)
}

// Before the buffer changes: makes the step (or continues the last one) with the bytes that are about to go. Returns where the step starts, -1
// when there is no history.
@(private)
EditHistoryBegin :: proc(e: ^Edit, from: int, to: int, count: int, group: EditGroup) -> int {
    h: ^EditHistory = &e.history
    if len(h.storage) == 0 {
        return -1
    }
    removed: int = to - from
    if h.top < h.used {
        h.used = h.top                                   // an edit after an undo drops what could be redone
    }
    if group != .NONE && group == h.group && h.used > 0 {
        last: int = h.used - EditFooterRead(h, h.used)
        record: EditRecord = EditRecordRead(h, last)
        continues: bool
        switch group {
        case .NONE:
        case .TYPING:
            continues = removed == 0 && record.removed == 0 && from == int(record.at) + int(record.inserted)
        case .DELETING_BACK:
            continues = count == 0 && record.inserted == 0 && to == int(record.at)
        case .DELETING_FORWARD:
            continues = count == 0 && record.inserted == 0 && from == int(record.at)
        }
        // the footer is rewritten at the end, so its bytes are free to take
        dropped: int = EditHistoryRoom(h, removed + count, true) if continues else -1
        if dropped >= 0 {
            last -= dropped
            record = EditRecordRead(h, last)
            switch group {
            case .NONE, .TYPING:
            case .DELETING_BACK:
                body: int = last + EDIT_HEADER
                copy(h.storage[body + removed:h.used - EDIT_FOOTER + removed], h.storage[body:h.used - EDIT_FOOTER])
                copy(h.storage[body:body + removed], e.buffer[from:to])
                record.removed += i32(removed)
                record.at = i32(from)
            case .DELETING_FORWARD:
                end: int = last + EDIT_HEADER + int(record.removed)
                copy(h.storage[end:end + removed], e.buffer[from:to])
                record.removed += i32(removed)
            }
            EditRecordWrite(h, last, record)
            return last
        }
    }
    need: int = EDIT_HEADER + removed + count + EDIT_FOOTER
    if need > len(h.storage) || EditHistoryRoom(h, need, false) < 0 {
        EditHistoryClear(h)                              // a gap would make undo land on the wrong text
        return -1
    }
    start: int = h.used
    EditRecordWrite(h, start, EditRecord{
        at = i32(from), removed = i32(removed), cursor_before = i32(e.cursor), anchor_before = i32(e.anchor),
        selecting_before = e.selecting,
    })
    copy(h.storage[start + EDIT_HEADER:start + EDIT_HEADER + removed], e.buffer[from:to])
    return start
}

// After the buffer changed: the inserted bytes and the footer of the step that `EditHistoryBegin` made.
@(private)
EditHistoryEnd :: proc(e: ^Edit, record_at: int, from: int, count: int, group: EditGroup) {
    h: ^EditHistory = &e.history
    if record_at < 0 {
        h.group = .NONE
        return
    }
    record: EditRecord = EditRecordRead(h, record_at)
    inserted_at: int = record_at + EDIT_HEADER + int(record.removed) + int(record.inserted)
    copy(h.storage[inserted_at:inserted_at + count], e.buffer[from:from + count])
    record.inserted += i32(count)
    record.cursor_after = i32(e.cursor)
    EditRecordWrite(h, record_at, record)
    end: int = record_at + EditRecordSize(record)
    EditFooterWrite(h, end, end - record_at)
    h.used = end
    h.top = end
    h.group = group
}

// Replaces [from, to) with `bytes` without touching the history; false when it does not fit.
@(private)
EditSplice :: proc(e: ^Edit, from: int, to: int, bytes: []u8) -> bool {
    if from < 0 || to > e.length || from > to || e.length - (to - from) + len(bytes) > len(e.buffer) {
        return false
    }
    tail: int = e.length - to
    copy(e.buffer[from + len(bytes):from + len(bytes) + tail], e.buffer[to:e.length])
    copy(e.buffer[from:], bytes)
    e.length += len(bytes) - (to - from)
    return true
}

// Undoes the last step. False when there is nothing to undo.
EditUndo :: proc(e: ^Edit) -> bool {
    h: ^EditHistory = &e.history
    if h.top == 0 {
        return false
    }
    start: int = h.top - EditFooterRead(h, h.top)
    record: EditRecord = EditRecordRead(h, start)
    body: int = start + EDIT_HEADER
    if !EditSplice(e, int(record.at), int(record.at) + int(record.inserted), h.storage[body:body + int(record.removed)]) {
        EditHistoryClear(h)                              // the text was changed behind our back
        return false
    }
    e.cursor = clamp(int(record.cursor_before), 0, e.length)
    e.anchor = clamp(int(record.anchor_before), 0, e.length)
    e.selecting = record.selecting_before
    h.top = start
    h.group = .NONE
    return true
}

// Redoes the last undone step. False when there is nothing to redo.
EditRedo :: proc(e: ^Edit) -> bool {
    h: ^EditHistory = &e.history
    if h.top >= h.used {
        return false
    }
    record: EditRecord = EditRecordRead(h, h.top)
    body: int = h.top + EDIT_HEADER + int(record.removed)
    if !EditSplice(e, int(record.at), int(record.at) + int(record.removed), h.storage[body:body + int(record.inserted)]) {
        EditHistoryClear(h)
        return false
    }
    e.cursor = clamp(int(record.cursor_after), 0, e.length)
    e.selecting = false
    h.top += EditRecordSize(record)
    h.group = .NONE
    return true
}

// ---- clipboard ------------------------------------------------------------------------------------------------------------------------------------------------------

// Copies the selection to the clipboard of the Ui (the terminal gets it with OSC 52). False without a selection or when it is too long.
EditCopy :: proc(ui: ^Ui, e: ^Edit) -> bool {
    selection: string = EditSelection(e)
    return selection != "" && UiCopy(ui, selection)
}

// Puts `text` in (a paste), over the selection. Returns whether the text changed.
EditPaste :: proc(e: ^Edit, text: string, multiline: bool) -> bool {
    return EditInsert(e, text, .MULTI_LINE if multiline else .SINGLE_LINE)
}

// ---- keys and the mouse ---------------------------------------------------------------------------------------------------------------------------------------------

// One key of a text field:
//   Left Right Home End, Ctrl+A Ctrl+E     move by character (Home and End: the text)   Ctrl+Left Ctrl+Right Alt+B Alt+F  by word
//   Shift with any move                    select
//   Backspace Delete Ctrl+D                delete a character (or the selection)       Ctrl+W Alt+Backspace  the word before
//   Ctrl+U Ctrl+K                          delete to the start / to the end
//   Ctrl+C Ctrl+X Ctrl+V                   copy / cut / paste (the clipboard of the Ui)
//   Ctrl+Z Ctrl+_ Ctrl+/                   undo      Ctrl+Y Ctrl+Shift+Z  redo
//   Esc                                    drops the selection
// A key is left to the program (`used` false) when it does nothing here: Ctrl+C with nothing selected, undo with nothing to undo, Tab.
// `secret`: nothing is copied out (a password).
EditKey :: proc(ui: ^Ui, e: ^Edit, key: tui.Key, multiline: bool = false, secret: bool = false) -> (used: bool, edited: bool) {
    text: string = EditText(e)
    ctrl: bool = .CTRL in key.modifiers
    alt: bool = .ALT in key.modifiers
    shift: bool = .SHIFT in key.modifiers
    from, to, has_selection := EditRange(e)
    used = true
    #partial switch key.code {
    case .CHARACTER:
        character: rune = key.character
        switch {
        case !ctrl && !alt && .SUPER not_in key.modifiers:
            if character < 0x20 || character == 0x7f {
                return false, false
            }
            encoded, size := utf8.encode_rune(character)
            edited = EditType(e, string(encoded[:size]))
        case ctrl && (character == 'y' || character == 'Z' || (character == 'z' && shift)):
            edited = EditRedo(e)
            used = edited                                // nothing to redo: the key is the program's
        case ctrl && (character == 'z' || character == '_' || character == '/'):
            edited = EditUndo(e)
            used = edited
        case ctrl && (character == 'c' || character == 'x'):
            if !has_selection || secret {
                return false, false
            }
            if !EditCopy(ui, e) {
                return false, false
            }
            if character == 'x' {
                edited = EditDelete(e, from, to)
            }
        case ctrl && character == 'v':
            clipboard: string = UiClipboard(ui)
            if clipboard == "" {
                return false, false
            }
            edited = EditPaste(e, clipboard, multiline)
        case ctrl && character == 'a':
            EditMove(e, 0, shift)
        case ctrl && character == 'e':
            EditMove(e, e.length, shift)
        case ctrl && character == 'u':
            edited = EditDelete(e, 0, e.cursor)
        case ctrl && character == 'k':
            edited = EditDelete(e, e.cursor, e.length)
        case ctrl && character == 'w':
            edited = EditDelete(e, from, to) if has_selection else EditDelete(e, EditWordStart(text, e.cursor), e.cursor)
        case ctrl && character == 'd':
            edited = EditDelete(e, from, to) if has_selection else EditDelete(e, e.cursor, EditNext(e, e.cursor), .DELETING_FORWARD)
        case alt && character == 'b':
            EditMove(e, EditWordStart(text, e.cursor), shift)
        case alt && character == 'f':
            EditMove(e, EditWordEnd(text, e.cursor), shift)
        case:
            return false, false
        }
    case .BACKSPACE:
        switch {
        case has_selection:
            edited = EditDelete(e, from, to)
        case alt || ctrl:
            edited = EditDelete(e, EditWordStart(text, e.cursor), e.cursor)
        case:
            edited = EditDelete(e, EditPrevious(e, e.cursor), e.cursor, .DELETING_BACK)
        }
    case .DELETE:
        if has_selection {
            edited = EditDelete(e, from, to)
        } else {
            edited = EditDelete(e, e.cursor, EditNext(e, e.cursor), .DELETING_FORWARD)
        }
    case .LEFT:
        switch {
        case has_selection && !shift:
            EditMove(e, from, false)                     // collapses to its start
        case ctrl || alt:
            EditMove(e, EditWordStart(text, e.cursor), shift)
        case:
            EditMove(e, EditPrevious(e, e.cursor), shift)
        }
    case .RIGHT:
        switch {
        case has_selection && !shift:
            EditMove(e, to, false)
        case ctrl || alt:
            EditMove(e, EditWordEnd(text, e.cursor), shift)
        case:
            EditMove(e, EditNext(e, e.cursor), shift)
        }
    case .HOME:
        EditMove(e, 0, shift)
    case .END:
        EditMove(e, e.length, shift)
    case .ESCAPE:
        if has_selection {
            e.selecting = false
        } else {
            used = false
        }
    case:
        used = false
    }
    return
}

// A left press at byte `at`: one click places the caret, two select the word, three the line; with Shift the selection reaches to it.
EditClick :: proc(e: ^Edit, at: int, clicks: u8, extend: bool) {
    text: string = EditText(e)
    switch {
    case extend:
        EditMove(e, at, true)
    case clicks == 2:
        from: int = at
        to: int = at
        for from > 0 && !EditBlank(text[from - 1]) {
            from -= 1
        }
        for to < len(text) && !EditBlank(text[to]) {
            to += 1
        }
        EditMove(e, from, false)
        EditMove(e, to, true)
    case clicks >= 3:
        from: int = 0
        for index := at; index > 0; index -= 1 {
            if text[index - 1] == '\n' {
                from = index
                break
            }
        }
        to: int = len(text)
        for index := at; index < len(text); index += 1 {
            if text[index] == '\n' {
                to = index
                break
            }
        }
        EditMove(e, from, false)
        EditMove(e, to, true)
    case:
        EditMove(e, at, false)
    }
}

// A drag with the left button: the selection runs from where the press was.
EditDrag :: proc(e: ^Edit, at: int) {
    EditMove(e, at, true)
}

@(test)
EditTest :: proc(t: ^testing.T) {
    buffer: [32]u8
    undo: [256]u8
    e: Edit
    EditInit(&e, buffer[:], undo[:])

    // typing a word is one step, the next word another
    for character in "ab cd" {
        encoded, size := utf8.encode_rune(character)
        EditType(&e, string(encoded[:size]))
    }
    testing.expect_value(t, EditText(&e), "ab cd")
    EditUndo(&e)
    testing.expect_value(t, EditText(&e), "ab ")
    EditUndo(&e)
    testing.expect_value(t, EditText(&e), "")
    testing.expect(t, !EditUndo(&e))
    EditRedo(&e)
    EditRedo(&e)
    testing.expect_value(t, EditText(&e), "ab cd")
    testing.expect_value(t, e.cursor, 5)
    testing.expect(t, !EditRedo(&e))

    // an edit after an undo drops the redo steps
    EditUndo(&e)
    EditType(&e, "!")
    testing.expect(t, !EditRedo(&e))
    testing.expect_value(t, EditText(&e), "ab !")

    // Backspaces in a row are one step and undo gives the selection state back
    EditSet(&e, "hello")
    for _ in 0 ..< 3 {
        EditDelete(&e, EditPrevious(&e, e.cursor), e.cursor, .DELETING_BACK)
    }
    testing.expect_value(t, EditText(&e), "he")
    EditUndo(&e)
    testing.expect_value(t, EditText(&e), "hello")
    testing.expect_value(t, e.cursor, 5)
    EditRedo(&e)
    testing.expect_value(t, EditText(&e), "he")
    // Delete forward runs
    EditMove(&e, 0, false)
    EditDelete(&e, 0, EditNext(&e, 0), .DELETING_FORWARD)
    EditDelete(&e, 0, EditNext(&e, 0), .DELETING_FORWARD)
    testing.expect_value(t, EditText(&e), "")
    EditUndo(&e)
    testing.expect_value(t, EditText(&e), "he")

    // word movement
    testing.expect_value(t, EditWordStart("one two  three", 14), 9)
    testing.expect_value(t, EditWordStart("one two  three", 9), 4)
    testing.expect_value(t, EditWordEnd("one two", 0), 3)
    testing.expect_value(t, EditWordEnd("one two", 3), 7)
}

@(test)
EditFullTest :: proc(t: ^testing.T) {
    buffer: [6]u8
    undo: [64]u8
    e: Edit
    EditInit(&e, buffer[:], undo[:])
    testing.expect(t, EditInsert(&e, "abcd"))
    // a paste is cut where it stops fitting, never inside a character
    testing.expect(t, EditInsert(&e, "xé", .RAW))
    testing.expect_value(t, EditText(&e), "abcdx")
    testing.expect(t, e.full)
    e.full = false
    testing.expect(t, EditInsert(&e, "y"))
    testing.expect(t, !EditInsert(&e, "z"))
    testing.expect(t, e.full)
    testing.expect_value(t, EditText(&e), "abcdxy")
    // single line cleaning
    EditSet(&e, "")
    testing.expect(t, EditInsert(&e, "a\r\nb\tc", .SINGLE_LINE))
    testing.expect_value(t, EditText(&e), "a b c")
    EditSet(&e, "")
    testing.expect(t, EditInsert(&e, "a\r\nb\tc", .MULTI_LINE))
    testing.expect_value(t, EditText(&e), "a\nb")
    testing.expect(t, e.full)
    // undo restores what a replaced selection held
    EditSet(&e, "hello")
    e.anchor = 1
    e.selecting = true
    e.cursor = 4
    EditInsert(&e, "i")
    testing.expect_value(t, EditText(&e), "hio")
    EditUndo(&e)
    testing.expect_value(t, EditText(&e), "hello")
    testing.expect_value(t, EditSelection(&e), "ell")

    // history too small for a step: the history is dropped, the edit still happens
    tiny: [20]u8
    f: Edit
    EditInit(&f, buffer[:], tiny[:])
    EditInsert(&f, "ab")
    testing.expect(t, !EditUndo(&f))
    // the oldest steps are dropped when the storage is full
    small: [100]u8
    g: Edit
    EditInit(&g, buffer[:], small[:])
    for character in "abcdef" {
        encoded, size := utf8.encode_rune(character)
        EditInsert(&g, string(encoded[:size]))
    }
    undone: int
    for EditUndo(&g) {
        undone += 1
    }
    testing.expect(t, undone >= 1 && undone < 6)
    expected: string = "abcdef"
    testing.expect_value(t, EditText(&g), expected[:6 - undone])
}

// Random edits against a small history: whatever was dropped, undoing everything and redoing everything must come back to the same text, and
// every undo must leave valid text.
@(test)
EditHistoryRandomTest :: proc(t: ^testing.T) {
    for seed in 0 ..< 40 {
        buffer: [24]u8
        undo: [160]u8
        e: Edit
        EditInit(&e, buffer[:], undo[:])
        state: u32 = u32(seed) * 2654435761 + 1
        for _ in 0 ..< 200 {
            state = state * 1664525 + 1013904223
            pick: u32 = state >> 16
            switch pick % 7 {
            case 0, 1:
                EditType(&e, "a" if pick & 0x100 == 0 else "é")
            case 2:
                EditDelete(&e, EditPrevious(&e, e.cursor), e.cursor, .DELETING_BACK)
            case 3:
                EditDelete(&e, e.cursor, EditNext(&e, e.cursor), .DELETING_FORWARD)
            case 4:
                at: int
                for _ in 0 ..< int(pick >> 3) % 12 {
                    at = EditNext(&e, at)
                }
                EditMove(&e, at, false)
            case 5:
                EditInsert(&e, "xyz世", .RAW)
            case 6:
                EditDelete(&e, 0, EditNext(&e, 0))
            }
            testing.expect(t, utf8.valid_string(EditText(&e)))
        }
        final: [24]u8
        copy(final[:], EditText(&e))
        length: int = e.length
        for EditUndo(&e) {
            testing.expect(t, utf8.valid_string(EditText(&e)))
        }
        for EditRedo(&e) {
            testing.expect(t, utf8.valid_string(EditText(&e)))
        }
        testing.expect_value(t, string(final[:length]), EditText(&e))
    }
}
