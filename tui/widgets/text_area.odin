package widgets

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import tui ".."

// A multi line text field, word wrapped to the width of the area. Memory as for `TextInput`: `TextAreaInit(&state, buffer, undo)`; nothing is
// allocated, the rows are found by walking the text each time (a few KB of text is a few microseconds).

TextAreaState :: struct {
    using edit: Edit,                                    // `scroll` is the first visible row
}

TextAreaOptions :: struct {
    placeholder: string,                                 // shown (muted) while the text is empty
    scrollbar: bool,                                     // a bar at the right edge when the text is taller than the area
    invalid: bool,
}

TextAreaInit :: proc(state: ^TextAreaState, buffer: []u8, undo: []u8 = nil) {
    state^ = {}
    EditInit(&state.edit, buffer, undo)
}

TextAreaText :: proc(state: ^TextAreaState) -> string {
    return EditText(&state.edit)
}

TextAreaSet :: proc(state: ^TextAreaState, text: string) -> bool {
    return EditSet(&state.edit, text)
}

// How many rows the text takes at `width` cells (the last cell of a row is kept for the caret).
TextAreaRows :: proc(state: ^TextAreaState, width: int) -> int {
    return TextAreaRowCount(EditText(&state.edit), width)
}

// Edits like `TextInput` (same keys, selection, copy, paste, undo, mouse) plus:
//   Enter                      new line
//   Up Down PageUp PageDown    move by wrapped row, keeping the column
//   Home End  Ctrl+A Ctrl+E    start / end of the line      Ctrl+Home Ctrl+End  start / end of the text
//   Ctrl+U Ctrl+K              delete to the start / end of the line (Ctrl+K at the end joins the next line)
// A triple click selects the line, the wheel scrolls three rows. Pastes keep their line breaks. Returns true when the text changed.
TextArea :: proc(ui: ^Ui, area: tui.Rect, state: ^TextAreaState, options: TextAreaOptions = {}) -> (changed: bool) {
    state.full = false
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    e: ^Edit = &state.edit
    e.cursor = clamp(e.cursor, 0, e.length)
    UiHover(ui, state, area)
    UiAccess(ui, {role = .TEXT_FIELD, name = options.placeholder, text = EditText(e), rect = area, focusable = true, focused = UiFocused(ui, state)})

    body: tui.Rect = area
    bar: tui.Rect
    if options.scrollbar && area.width > 1 && TextAreaRowCount(EditText(e), area.width) > area.height {
        bar, body = tui.TuiRectCutRight(area, 1)
    }
    follow: bool

    if UiFocused(ui, state) {
        for event, index in ui.events {
            if ui.handled[index] {
                continue
            }
            #partial switch value in event {
            case tui.Key:
                used, edited, vertical := TextAreaKey(ui, e, value, body.width, max(body.height - 1, 1))
                if used {
                    UiConsume(ui, index)
                    follow = true
                }
                if !vertical {
                    e.goal_set = false
                }
                changed ||= edited
            case tui.Paste:
                if EditPaste(e, value.text, true) {
                    changed = true
                }
                UiConsume(ui, index)
                follow = true
                e.goal_set = false
            }
        }
    }

    it: EventIter
    for mouse, index in UiNextMouse(ui, state, area, &it) {
        in_body: bool = tui.TuiRectContains(body, mouse.x, mouse.y) || ui.active == state
        text: string = EditText(e)
        rows: int = TextAreaRowCount(text, body.width)
        row: TextAreaRow = TextAreaRowAt(text, body.width, clamp(e.scroll + mouse.y - body.y, 0, rows - 1))
        at: int = TextAreaByteInRow(text, row, mouse.x - body.x)
        #partial switch mouse.kind {
        case .PRESS:
            if mouse.button != .LEFT || !in_body {
                continue
            }
            UiFocus(ui, state)
            ui.active = state
            EditClick(e, at, mouse.clicks, .SHIFT in mouse.modifiers)
            e.goal_set = false
            follow = true
        case .DRAG:
            if ui.active != state {
                continue
            }
            EditDrag(e, at)
            e.goal_set = false
            follow = true
        case .RELEASE:
            if ui.active != state {
                continue
            }
            ui.active = nil
        case .WHEEL_UP:
            e.scroll -= 3
        case .WHEEL_DOWN:
            e.scroll += 3
        case:
            continue
        }
        UiConsume(ui, index)
    }

    text: string = EditText(e)
    rows: int = TextAreaRowCount(text, body.width)
    caret_row: int = TextAreaRowOf(text, body.width, e.cursor)
    if follow {
        if caret_row < e.scroll {
            e.scroll = caret_row
        }
        if caret_row >= e.scroll + body.height {
            e.scroll = caret_row - body.height + 1
        }
    }
    e.scroll = clamp(e.scroll, 0, max(rows - body.height, 0))

    base: tui.Style = StylePatch(ui.theme.text, ui.theme.input)
    if options.invalid {
        base = StylePatch(base, ui.theme.invalid)
    }
    tui.TuiFill(ui.t, body, ' ', base)
    focused: bool = UiFocused(ui, state)
    if e.length == 0 && options.placeholder != "" {
        TextDraw(ui.t, body.x, body.y, options.placeholder, StylePatch(base, ui.theme.muted), body.width)
    }
    selected: tui.Style = StylePatch(base, ui.theme.selected)
    from, to, has_selection := EditRange(e)
    has_selection &&= focused
    row: TextAreaRow = TextAreaRowAt(text, body.width, e.scroll)
    for line in 0 ..< body.height {
        if row.start > len(text) {
            break
        }
        y: int = body.y + line
        cell: int
        position: int = row.start
        for position < row.end {
            bytes, width := TextCluster(text[position:row.end])
            bytes = max(bytes, 1)
            at: int = position
            position += bytes
            if cell + width > body.width {
                break
            }
            if width > 0 {
                character, _ := utf8.decode_rune_in_string(text[at:])
                style: tui.Style = selected if has_selection && at >= from && at < to else base
                tui.TuiPut(ui.t, body.x + cell, y, character, style)
            }
            cell += width
        }
        // a selected line break shows as one selected cell after the line
        if has_selection && !row.soft && row.end < len(text) && row.end >= from && row.end < to && cell < body.width {
            tui.TuiPut(ui.t, body.x + cell, y, ' ', selected)
        }
        next, more := TextAreaRowNext(text, row)
        if !more {
            break
        }
        row = TextAreaRowFrom(text, body.width, next)
    }

    if bar.width > 0 {
        TextAreaBar(ui, bar, rows, body.height, e.scroll)
    }

    cx: int = body.x + min(TextCells(text[TextAreaRowAt(text, body.width, caret_row).start:e.cursor]), body.width - 1)
    cy: int = body.y + caret_row - e.scroll
    if focused && caret_row >= e.scroll && caret_row < e.scroll + body.height && tui.TuiRectContains(tui.TuiClipRect(ui.t), cx, cy) {
        tui.TuiCursor(ui.t, cx, cy, true)
    }
    return changed
}

// One screen row of wrapped text: bytes [start, end). A `soft` row ends where the text was wrapped, not at a line break or the end.
@(private)
TextAreaRow :: struct {
    start, end: int,
    soft: bool,
}

// The row that starts at byte `start`, breaking after spaces where possible (a word longer than a row breaks anywhere). The last cell stays free
// for the caret; spaces may run into it.
@(private)
TextAreaRowFrom :: proc(text: string, width: int, start: int) -> TextAreaRow {
    limit: int = max(width - 1, 1)
    line_end: int = len(text)
    if newline := strings.index_byte(text[start:], '\n'); newline >= 0 {
        line_end = start + newline
    }
    cell: int
    space: int = -1
    position: int = start
    for position < line_end {
        bytes, w := TextCluster(text[position:line_end])
        bytes = max(bytes, 1)
        if bytes == 1 && text[position] == ' ' {
            cell += w
            position += bytes
            space = position
            continue
        }
        if cell + w > limit && position > start {
            cut: int = space if space > start else position
            return {start, cut, true}
        }
        cell += w
        position += bytes
    }
    return {start, line_end, false}
}

// Where the row after `row` starts; false when `row` is the last.
@(private)
TextAreaRowNext :: proc(text: string, row: TextAreaRow) -> (start: int, ok: bool) {
    if row.soft {
        return row.end, true
    }
    if row.end < len(text) {
        return row.end + 1, true
    }
    return 0, false
}

@(private)
TextAreaRowCount :: proc(text: string, width: int) -> int {
    count: int = 1
    row: TextAreaRow = TextAreaRowFrom(text, width, 0)
    for {
        next, ok := TextAreaRowNext(text, row)
        if !ok {
            return count
        }
        row = TextAreaRowFrom(text, width, next)
        count += 1
    }
}

// Row number `index` (the last one when there are fewer).
@(private)
TextAreaRowAt :: proc(text: string, width: int, index: int) -> TextAreaRow {
    row: TextAreaRow = TextAreaRowFrom(text, width, 0)
    for _ in 0 ..< index {
        next, ok := TextAreaRowNext(text, row)
        if !ok {
            break
        }
        row = TextAreaRowFrom(text, width, next)
    }
    return row
}

// The row the caret at byte `at` is drawn on: the end of a soft row is the start of the next one.
@(private)
TextAreaRowOf :: proc(text: string, width: int, at: int) -> int {
    row: TextAreaRow = TextAreaRowFrom(text, width, 0)
    index: int
    for {
        if at >= row.start && (at < row.end || (at == row.end && !row.soft)) {
            return index
        }
        next, ok := TextAreaRowNext(text, row)
        if !ok {
            return index
        }
        row = TextAreaRowFrom(text, width, next)
        index += 1
    }
}

// The byte of `row` nearest to cell `cell`. Never the end of a soft row: the caret would show on the next one.
@(private)
TextAreaByteInRow :: proc(text: string, row: TextAreaRow, cell: int) -> int {
    column: int
    position: int = row.start
    for position < row.end {
        bytes, width := TextCluster(text[position:row.end])
        bytes = max(bytes, 1)
        if column + width / 2 >= cell {
            break
        }
        if row.soft && position + bytes == row.end {
            break
        }
        column += width
        position += bytes
    }
    return position
}

@(private)
TextAreaBar :: proc(ui: ^Ui, bar: tui.Rect, rows: int, visible: int, scroll: int) {
    tui.TuiFill(ui.t, bar, '│', ui.theme.scrollbar_track)
    thumb: int = clamp(bar.height * visible / max(rows, 1), 1, bar.height)
    travel: int = bar.height - thumb
    top: int = scroll * travel / max(rows - visible, 1)
    tui.TuiFill(ui.t, {bar.x, bar.y + top, 1, thumb}, '█', ui.theme.scrollbar_thumb)
}

// The keys that mean more in several lines; the rest go to `EditKey`. `vertical` is an Up / Down move, which keeps the goal column.
@(private)
TextAreaKey :: proc(ui: ^Ui, e: ^Edit, key: tui.Key, width: int, page: int) -> (used: bool, edited: bool, vertical: bool) {
    text: string = EditText(e)
    ctrl: bool = .CTRL in key.modifiers
    shift: bool = .SHIFT in key.modifiers
    used = true
    line_start: int = strings.last_index_byte(text[:e.cursor], '\n') + 1
    line_end: int = len(text)
    if newline := strings.index_byte(text[e.cursor:], '\n'); newline >= 0 {
        line_end = e.cursor + newline
    }
    step: int
    #partial switch key.code {
    case .ENTER:
        edited = EditInsert(e, "\n")
    case .UP:
        step = -1
    case .DOWN:
        step = 1
    case .PAGE_UP:
        step = -page
    case .PAGE_DOWN:
        step = page
    case .HOME:
        EditMove(e, 0 if ctrl else line_start, shift)
    case .END:
        EditMove(e, len(text) if ctrl else line_end, shift)
    case .CHARACTER:
        switch {
        case ctrl && key.character == 'a':
            EditMove(e, line_start, shift)
        case ctrl && key.character == 'e':
            EditMove(e, line_end, shift)
        case ctrl && key.character == 'u':
            edited = EditDelete(e, line_start, e.cursor)
        case ctrl && key.character == 'k':
            edited = EditDelete(e, e.cursor, line_end if line_end > e.cursor else min(line_end + 1, len(text)))
        case:
            used, edited = EditKey(ui, e, key, true)
        }
    case:
        used, edited = EditKey(ui, e, key, true)
    }
    if step == 0 {
        return
    }
    row: int = TextAreaRowOf(text, width, e.cursor)
    current: TextAreaRow = TextAreaRowAt(text, width, row)
    if !e.goal_set {
        e.goal = TextCells(text[current.start:e.cursor])
        e.goal_set = true
    }
    target: int = row + step
    switch {
    case target < 0:
        EditMove(e, 0, shift)
    case target >= TextAreaRowCount(text, width):
        EditMove(e, len(text), shift)
    case:
        EditMove(e, TextAreaByteInRow(text, TextAreaRowAt(text, width, target), e.goal), shift)
    }
    return true, false, true
}

@(private)
TextAreaRig :: proc(rig: ^UiRig, state: ^TextAreaState, area: tui.Rect, options: TextAreaOptions = {}) -> bool {
    UiRigBegin(rig)
    changed: bool = TextArea(&rig.ui, area, state, options)
    UiRigEnd(rig)
    return changed
}

@(test)
TextAreaScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        state: TextAreaState,
        buffer: [128]u8,
        undo: [128]u8,
        changes: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    TextAreaInit(&program.state, program.buffer[:], program.undo[:])

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if TextArea(ui, {1, 1, 12, 3}, &program.state, {placeholder = "notes"}) {
            program.changes += 1
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .TEXT_FIELD, "notes")
            return ok && node.text == "" && node.focusable && !node.focused && node.rect == tui.Rect{1, 1, 12, 3}
        }, "the empty area lists itself with its placeholder as the name"),
        ClickOn(.TEXT_FIELD, "notes"),
        Type("one"),
        Key(.ENTER),
        Type("two"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .TEXT_FIELD, "notes")
            return node.focused && node.text == "one\ntwo" && RowHas(c, 2, "two") && (cast(^Program)c.data).changes > 0
        }, "typing and Enter fill two lines, the listing has the text"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, failure.message)
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
TextAreaTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 6)
    defer UiRigDestroy(rig)
    buffer: [128]u8
    undo: [1024]u8
    state: TextAreaState
    TextAreaInit(&state, buffer[:], undo[:])
    UiFocus(&rig.ui, &state)
    area: tui.Rect = {1, 1, 8, 4}

    TextAreaRig(rig, &state, area, {placeholder = "notes"})
    testing.expect_value(t, UiRigRow(rig, 1), " notes")

    // Enter makes a line, long lines wrap at a space (one cell is kept for the caret)
    UiRigType(rig, "one two three")
    UiRigKey(rig, .ENTER)
    UiRigType(rig, "世界")
    testing.expect(t, TextAreaRig(rig, &state, area))
    testing.expect_value(t, TextAreaText(&state), "one two three\n世界")
    testing.expect_value(t, UiRigRow(rig, 1), " one two")
    testing.expect_value(t, UiRigRow(rig, 2), " three")
    testing.expect_value(t, UiRigRow(rig, 3), " 世界")
    testing.expect_value(t, TextAreaRows(&state, 8), 3)
    testing.expect_value(t, rig.screen.cursor_x, 5)
    testing.expect_value(t, rig.screen.cursor_y, 3)

    // Up keeps the column (cell 4 of "three" is not past its end), Backspace over a wide character removes it whole
    UiRigKey(rig, .BACKSPACE)
    UiRigKey(rig, .UP)
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, TextAreaText(&state), "one two three\n世")
    testing.expect_value(t, rig.screen.cursor_y, 2)
    testing.expect_value(t, rig.screen.cursor_x, 3)
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .DOWN)
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, state.cursor, len(TextAreaText(&state)))

    // Home and End work on the line, Shift+Up selects across a line break (drawn as one selected cell)
    UiRigKey(rig, .HOME)
    UiRigKey(rig, .UP, modifiers = {.SHIFT})
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, EditSelection(&state.edit), "three\n")
    testing.expect(t, UiRigCell(rig, 6, 2).style.bg == rig.ui.theme.selected.bg)
    // undo gives the deleted character back, redo deletes it again
    UiRigKey(rig, .END, modifiers = {.CTRL})
    UiRigKey(rig, .CHARACTER, 'z', {.CTRL})
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, TextAreaText(&state), "one two three\n世界")
    UiRigKey(rig, .CHARACTER, 'y', {.CTRL})
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, TextAreaText(&state), "one two three\n世")

    // a paste keeps its lines, tabs become spaces
    UiRigPush(rig, tui.Paste{text = "a\r\nb\tc"})
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, TextAreaText(&state), "one two three\n世a\nb    c")
}

@(test)
TextAreaScrollTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 6)
    defer UiRigDestroy(rig)
    buffer: [128]u8
    state: TextAreaState
    TextAreaInit(&state, buffer[:])
    area: tui.Rect = {0, 0, 6, 3}

    TextAreaSet(&state, "1\n2\n3\n4\n5\n6")
    TextAreaRig(rig, &state, area, {scrollbar = true})
    testing.expect_value(t, state.scroll, 0)
    testing.expect_value(t, UiRigRow(rig, 0), "1    █")
    // the bar has a thumb at the top
    testing.expect_value(t, UiRigCell(rig, 5, 0).character, '█')
    testing.expect_value(t, UiRigCell(rig, 5, 2).character, '│')

    // the wheel scrolls three rows and stops at the end
    UiRigMouse(rig, .WHEEL_DOWN, 1, 1, .NONE)
    TextAreaRig(rig, &state, area, {scrollbar = true})
    testing.expect_value(t, state.scroll, 3)
    testing.expect_value(t, UiRigRow(rig, 0), "4    │")
    UiRigMouse(rig, .WHEEL_DOWN, 1, 1, .NONE)
    TextAreaRig(rig, &state, area, {scrollbar = true})
    testing.expect_value(t, state.scroll, 3)
    testing.expect_value(t, UiRigCell(rig, 5, 2).character, '█')
    UiRigMouse(rig, .WHEEL_UP, 1, 1, .NONE)
    TextAreaRig(rig, &state, area, {scrollbar = true})
    testing.expect_value(t, state.scroll, 0)

    // a click focuses and places the caret on the row it is drawn in; moving the caret down scrolls to keep it visible
    UiRigMouse(rig, .PRESS, 0, 2)
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, state.cursor, 4)
    UiRigMouse(rig, .RELEASE, 0, 2)
    for _ in 0 ..< 3 {
        UiRigKey(rig, .DOWN)
    }
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, state.cursor, 10)
    testing.expect_value(t, state.scroll, 3)
    testing.expect_value(t, rig.screen.cursor_y, 2)
    // page up goes back by a page minus one row
    UiRigKey(rig, .PAGE_UP)
    TextAreaRig(rig, &state, area)
    testing.expect_value(t, state.cursor, 6)

    // zero size and one cell wide areas
    testing.expect(t, !TextAreaRig(rig, &state, {0, 0, 0, 3}))
    TextAreaRig(rig, &state, {0, 0, 1, 1})
}

@(test)
TextAreaFullTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 4)
    defer UiRigDestroy(rig)
    buffer: [8]u8
    state: TextAreaState
    TextAreaInit(&state, buffer[:])
    UiFocus(&rig.ui, &state)
    UiRigType(rig, "ab")
    UiRigKey(rig, .ENTER)
    UiRigType(rig, "cdefgh")
    TextAreaRig(rig, &state, {0, 0, 10, 3})
    testing.expect_value(t, TextAreaText(&state), "ab\ncdefg")
    testing.expect(t, state.full)
    UiRigPush(rig, tui.Paste{text = "xyz"})
    TextAreaRig(rig, &state, {0, 0, 10, 3})
    testing.expect_value(t, TextAreaText(&state), "ab\ncdefg")
    testing.expect(t, state.full)
}
