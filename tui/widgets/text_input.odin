package widgets

import "core:testing"
import tui ".."
import unicode "../../unicode_data"

// A one line text field.
//
// Memory is yours: `TextInputInit(&state, buffer, undo)` gives it the bytes the text lives in (typing, a paste or a key that would not fit is
// cut or refused, `state.full` tells it for the frame) and the bytes that hold the undo history (leave it empty for no undo; 2 KB keep dozens
// of steps, a step costs about 40 bytes plus the text it changed). The state must stay where it is while the field is shown: its address is the
// identity of the field (focus, hover, drag).

TextInputState :: struct {
    using edit: Edit,
    submitted: bool,                                     // Enter was pressed this frame
}

TextInputOptions :: struct {
    placeholder: string,                                 // shown (muted) while the field is empty
    mask: rune,                                          // shown for every character instead of it, 0 for none (a password: '•')
    invalid: bool,                                       // patches theme.invalid over the text style
}

TextInputInit :: proc(state: ^TextInputState, buffer: []u8, undo: []u8 = nil) {
    state^ = {}
    EditInit(&state.edit, buffer, undo)
}

TextInputText :: proc(state: ^TextInputState) -> string {
    return EditText(&state.edit)
}

// Replaces the text (the caret goes to its end, the history is dropped). False when it does not fit.
TextInputSet :: proc(state: ^TextInputState, text: string) -> bool {
    return EditSet(&state.edit, text)
}

// A one-line text field. While focused it takes the printable keys and pastes, and the keys of `EditKey` (move, select with Shift, delete by
// character, word or line, copy, cut, paste, undo, redo); Enter sets `submitted`. A click focuses it and places the caret, a drag selects, two
// clicks select a word (everything in a masked field: words would show where its spaces are), three clicks all of it, Shift+click extends the
// selection. Ctrl+C and Ctrl+X are left to the program without a selection, Ctrl+V without anything copied; a masked field never copies.
// The terminal cursor shows at the caret. Returns true when the text changed.
TextInput :: proc(ui: ^Ui, area: tui.Rect, state: ^TextInputState, options: TextInputOptions = {}) -> (changed: bool) {
    state.submitted = false
    state.full = false
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    e: ^Edit = &state.edit
    e.cursor = clamp(e.cursor, 0, e.length)
    UiHover(ui, state, area)
    UiAccess(ui, {role = .TEXT_FIELD, name = options.placeholder, text = string(e.buffer[:e.length]) if options.mask == 0 else "", rect = area, focusable = true, focused = UiFocused(ui, state)})

    if UiFocused(ui, state) {
        for event, index in ui.events {
            if ui.handled[index] {
                continue
            }
            #partial switch value in event {
            case tui.Key:
                if value.code == .ENTER {
                    state.submitted = true
                    UiConsume(ui, index)
                    continue
                }
                used, edited := EditKey(ui, e, value, false, options.mask != 0)
                if used {
                    UiConsume(ui, index)
                }
                changed ||= edited
            case tui.Paste:
                if EditPaste(e, value.text, false) {
                    changed = true
                }
                UiConsume(ui, index)
            }
        }
    }

    it: EventIter
    for mouse, index in UiNextMouse(ui, state, area, &it) {
        at: int = TextInputByteAt(e, options, mouse.x - area.x + e.scroll)
        #partial switch mouse.kind {
        case .PRESS:
            if mouse.button != .LEFT {
                continue
            }
            UiFocus(ui, state)
            ui.active = state
            clicks: u8 = 3 if options.mask != 0 && mouse.clicks == 2 else mouse.clicks
            EditClick(e, at, clicks, .SHIFT in mouse.modifiers)
        case .DRAG:
            if ui.active != state {
                continue
            }
            EditDrag(e, at)
        case .RELEASE:
            if ui.active != state {
                continue
            }
            ui.active = nil
        case:
            continue                                     // the wheel is not ours
        }
        UiConsume(ui, index)
    }

    // The caret stays on screen, and the last cell is kept for it at the end of the text.
    caret: int = TextInputCells(e, options, e.cursor)
    if caret - e.scroll >= area.width {
        e.scroll = caret - area.width + 1
    }
    if caret < e.scroll {
        e.scroll = caret
    }
    e.scroll = clamp(e.scroll, 0, max(TextInputCells(e, options, e.length) - area.width + 1, 0))

    base: tui.Style = StylePatch(ui.theme.text, ui.theme.input)
    if options.invalid {
        base = StylePatch(base, ui.theme.invalid)
    }
    tui.TuiFill(ui.t, {area.x, area.y, area.width, 1}, ' ', base)
    focused: bool = UiFocused(ui, state)
    if e.length == 0 && options.placeholder != "" {
        TextDraw(ui.t, area.x, area.y, options.placeholder, StylePatch(base, ui.theme.muted), area.width)
    } else {
        selected: tui.Style = StylePatch(base, ui.theme.selected)
        from, to, has_selection := EditRange(e)
        has_selection &&= focused
        mask_width: int = unicode.RuneWidth(options.mask) if options.mask != 0 else 0
        text: string = EditText(e)
        cell: int
        position: int
        for position < len(text) {
            bytes, width := TextCluster(text[position:])
            bytes = max(bytes, 1)
            at: int = position
            position += bytes
            if options.mask != 0 {
                width = mask_width
            }
            if cell >= e.scroll && cell + width <= e.scroll + area.width && width > 0 {
                style: tui.Style = selected if has_selection && at >= from && at < to else base
                if options.mask != 0 {
                    tui.TuiPut(ui.t, area.x + cell - e.scroll, area.y, options.mask, style)
                } else {
                    tui.TuiPutCluster(ui.t, area.x + cell - e.scroll, area.y, text[at:at + bytes], style)
                }
            }
            cell += width
            if cell >= e.scroll + area.width {
                break
            }
        }
    }

    if x: int = area.x + caret - e.scroll; focused && tui.TuiRectContains(tui.TuiClipRect(ui.t), x, area.y) {
        tui.TuiCursor(ui.t, x, area.y, true)
    }
    return changed
}

// The cells the text before byte `upto` takes (a mask character counts for every character).
@(private)
TextInputCells :: proc(e: ^Edit, options: TextInputOptions, upto: int) -> int {
    text: string = string(e.buffer[:upto])
    if options.mask == 0 {
        return TextCells(text)
    }
    count: int
    for len(text) > 0 {
        bytes, _ := TextCluster(text)
        text = text[max(bytes, 1):]
        count += 1
    }
    return count * unicode.RuneWidth(options.mask)
}

// The byte of the character boundary nearest to cell `cell` of the text (counted from its start).
@(private)
TextInputByteAt :: proc(e: ^Edit, options: TextInputOptions, cell: int) -> int {
    text: string = EditText(e)
    column: int
    position: int
    for position < len(text) {
        bytes, width := TextCluster(text[position:])
        bytes = max(bytes, 1)
        if options.mask != 0 {
            width = unicode.RuneWidth(options.mask)
        }
        if column + width / 2 >= cell {
            break                                        // closer to the left edge of this character
        }
        column += width
        position += bytes
    }
    return position
}

@(private)
TextInputRig :: proc(rig: ^UiRig, state: ^TextInputState, area: tui.Rect, options: TextInputOptions = {}) -> bool {
    UiRigBegin(rig)
    changed: bool = TextInput(&rig.ui, area, state, options)
    UiRigEnd(rig)
    return changed
}

@(test)
TextInputTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 3)
    defer UiRigDestroy(rig)
    buffer: [32]u8
    undo: [512]u8
    state: TextInputState
    TextInputInit(&state, buffer[:], undo[:])
    area: tui.Rect = {2, 1, 10, 1}
    UiFocus(&rig.ui, &state)

    // placeholder while empty, then typing
    options: TextInputOptions = {placeholder = "name"}
    TextInputRig(rig, &state, area, options)
    testing.expect_value(t, UiRigRow(rig, 1), "  name")
    testing.expect(t, UiRigCell(rig, 2, 1).style.fg == rig.ui.theme.muted.fg)
    UiRigType(rig, "héllo")
    testing.expect(t, TextInputRig(rig, &state, area, options))
    testing.expect_value(t, TextInputText(&state), "héllo")
    testing.expect_value(t, UiRigRow(rig, 1), "  héllo")
    testing.expect_value(t, rig.screen.cursor_x, 7)
    testing.expect_value(t, rig.screen.cursor_y, 1)
    testing.expect(t, rig.screen.cursor_visible)

    // Backspace over a wide character removes the whole character
    UiRigType(rig, "世")
    TextInputRig(rig, &state, area)
    testing.expect_value(t, UiRigRow(rig, 1), "  héllo世")
    testing.expect_value(t, rig.screen.cursor_x, 9)
    UiRigKey(rig, .BACKSPACE)
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "héllo")

    // Shift+arrows select, the selection is drawn and typing replaces it
    UiRigKey(rig, .LEFT, modifiers = {.SHIFT})
    UiRigKey(rig, .LEFT, modifiers = {.SHIFT})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, EditSelection(&state.edit), "lo")
    testing.expect(t, UiRigCell(rig, 5, 1).style.bg == rig.ui.theme.selected.bg)
    testing.expect(t, UiRigCell(rig, 4, 1).style.bg != rig.ui.theme.selected.bg)
    UiRigType(rig, "p")
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "hélp")

    // Ctrl+Z undoes, Ctrl+Y redoes
    UiRigKey(rig, .CHARACTER, 'z', {.CTRL})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "héllo")
    UiRigKey(rig, .CHARACTER, 'y', {.CTRL})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "hélp")

    // copy, paste (the paste is made single line)
    UiRigKey(rig, .HOME)
    UiRigKey(rig, .END, modifiers = {.SHIFT})
    UiRigKey(rig, .CHARACTER, 'c', {.CTRL})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, UiClipboard(&rig.ui), "hélp")
    UiRigKey(rig, .END)
    UiRigKey(rig, .CHARACTER, 'v', {.CTRL})
    UiRigPush(rig, tui.Paste{text = "x\ny"})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "hélphélpx y")

    // Enter submits and is consumed
    UiRigKey(rig, .ENTER)
    TextInputRig(rig, &state, area)
    testing.expect(t, state.submitted)
    TextInputRig(rig, &state, area)
    testing.expect(t, !state.submitted)
}

@(test)
TextInputScrollTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 2)
    defer UiRigDestroy(rig)
    buffer: [32]u8
    state: TextInputState
    TextInputInit(&state, buffer[:])
    UiFocus(&rig.ui, &state)
    area: tui.Rect = {0, 0, 6, 1}

    // text longer than the field: the end shows, with the last cell kept for the caret
    TextInputSet(&state, "abcdefghij")
    TextInputRig(rig, &state, area)
    testing.expect_value(t, UiRigRow(rig, 0), "fghij")
    testing.expect_value(t, rig.screen.cursor_x, 5)
    // Home brings the start back
    UiRigKey(rig, .HOME)
    TextInputRig(rig, &state, area)
    testing.expect_value(t, UiRigRow(rig, 0), "abcdef")
    testing.expect_value(t, rig.screen.cursor_x, 0)
    // wide characters are never cut in half at the edge
    TextInputSet(&state, "世世世世")
    TextInputRig(rig, &state, area)
    testing.expect_value(t, UiRigRow(rig, 0), " 世世")
    // a click places the caret by the cell, taking the scroll into account
    TextInputSet(&state, "abcdefghij")
    TextInputRig(rig, &state, area)
    UiRigMouse(rig, .PRESS, 2, 0)
    TextInputRig(rig, &state, area)
    testing.expect_value(t, state.cursor, 7)
    UiRigMouse(rig, .RELEASE, 2, 0)
    TextInputRig(rig, &state, area)
    testing.expect(t, rig.ui.active == nil)
    // a field of one cell and one of no size do not crash
    TextInputRig(rig, &state, {0, 0, 1, 1})
    testing.expect(t, !TextInputRig(rig, &state, {0, 0, 0, 1}))
}

@(test)
TextInputMouseTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 2)
    defer UiRigDestroy(rig)
    buffer: [32]u8
    state: TextInputState
    TextInputInit(&state, buffer[:])
    TextInputSet(&state, "one two three")
    area: tui.Rect = {0, 0, 20, 1}

    // a click focuses the field and places the caret; a drag selects
    testing.expect(t, !UiFocused(&rig.ui, &state))
    UiRigMouse(rig, .PRESS, 4, 0)
    TextInputRig(rig, &state, area)
    testing.expect(t, UiFocused(&rig.ui, &state))
    testing.expect_value(t, state.cursor, 4)
    UiRigMouse(rig, .DRAG, 7, 0)
    TextInputRig(rig, &state, area)
    testing.expect_value(t, EditSelection(&state.edit), "two")
    UiRigMouse(rig, .RELEASE, 7, 0)
    TextInputRig(rig, &state, area)

    // two presses at once are a double click: the word; three: everything
    UiRigMouse(rig, .PRESS, 5, 0)
    UiRigMouse(rig, .RELEASE, 5, 0)
    UiRigMouse(rig, .PRESS, 5, 0)
    TextInputRig(rig, &state, area)
    testing.expect_value(t, EditSelection(&state.edit), "two")
    UiRigMouse(rig, .RELEASE, 5, 0)
    UiRigMouse(rig, .PRESS, 5, 0)
    TextInputRig(rig, &state, area)
    testing.expect_value(t, EditSelection(&state.edit), "one two three")

    // Shift+click extends
    UiRigPush(rig, tui.Mouse{kind = .RELEASE, button = .LEFT, x = 5, y = 0})
    UiRigMouse(rig, .PRESS, 0, 0)
    TextInputRig(rig, &state, area)
    UiRigPush(rig, tui.Mouse{kind = .RELEASE, button = .LEFT, x = 0, y = 0})
    UiRigPush(rig, tui.Mouse{kind = .PRESS, button = .LEFT, x = 3, y = 0, modifiers = {.SHIFT}})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, EditSelection(&state.edit), "one")
}

@(test)
TextInputMaskTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 2)
    defer UiRigDestroy(rig)
    buffer: [16]u8
    state: TextInputState
    TextInputInit(&state, buffer[:])
    UiFocus(&rig.ui, &state)
    area: tui.Rect = {0, 0, 10, 1}
    options: TextInputOptions = {mask = '•'}

    UiRigType(rig, "pw 世")
    TextInputRig(rig, &state, area, options)
    testing.expect_value(t, UiRigRow(rig, 0), "••••")
    testing.expect_value(t, TextInputText(&state), "pw 世")
    // a masked field never copies and a double click selects all of it
    UiRigKey(rig, .CHARACTER, 'a', {.CTRL})
    UiRigKey(rig, .HOME)
    UiRigKey(rig, .END, modifiers = {.SHIFT})
    UiRigKey(rig, .CHARACTER, 'c', {.CTRL})
    TextInputRig(rig, &state, area, options)
    testing.expect_value(t, UiClipboard(&rig.ui), "")
    UiRigMouse(rig, .PRESS, 1, 0)
    UiRigMouse(rig, .RELEASE, 1, 0)
    UiRigMouse(rig, .PRESS, 1, 0)
    TextInputRig(rig, &state, area, options)
    testing.expect_value(t, EditSelection(&state.edit), "pw 世")
}

@(test)
TextInputFullTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 2)
    defer UiRigDestroy(rig)
    buffer: [5]u8
    state: TextInputState
    TextInputInit(&state, buffer[:])
    UiFocus(&rig.ui, &state)
    area: tui.Rect = {0, 0, 10, 1}

    UiRigType(rig, "abcdefg")
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "abcde")
    testing.expect(t, state.full)
    // a paste is cut to what fits
    TextInputSet(&state, "ab")
    UiRigPush(rig, tui.Paste{text = "123456"})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "ab123")
    testing.expect(t, state.full)
    testing.expect(t, !TextInputSet(&state, "too long for it"))
    testing.expect_value(t, TextInputText(&state), "ab123")
    // without a history buffer there is no undo, and the key goes to the program
    UiRigKey(rig, .CHARACTER, 'z', {.CTRL})
    TextInputRig(rig, &state, area)
    it: EventIter
    _, left := UiUnhandled(&rig.ui, &it)
    testing.expect(t, left)
}

@(test)
TextInputClusterTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 3)
    defer UiRigDestroy(rig)
    buffer: [64]u8
    undo: [512]u8
    state: TextInputState
    TextInputInit(&state, buffer[:], undo[:])
    area: tui.Rect = {2, 1, 12, 1}
    UiFocus(&rig.ui, &state)

    // a paste of an accented letter, a flag and an emoji with a skin tone: each is one character for the caret, the width and the deletion
    UiRigPush(rig, tui.Paste{text = "é🇩🇪👍🏽x"})
    TextInputRig(rig, &state, area)
    testing.expect_value(t, UiRigRow(rig, 1), "  é🇩🇪👍🏽x")
    testing.expect_value(t, rig.screen.cursor_x, 2 + 1 + 2 + 2 + 1)
    UiRigKey(rig, .LEFT)
    UiRigKey(rig, .LEFT)
    TextInputRig(rig, &state, area)
    testing.expect_value(t, rig.screen.cursor_x, 2 + 1 + 2)
    UiRigKey(rig, .BACKSPACE)                            // removes the flag whole
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "é👍🏽x")
    UiRigKey(rig, .BACKSPACE)                            // and the accented letter with its accent
    TextInputRig(rig, &state, area)
    testing.expect_value(t, TextInputText(&state), "👍🏽x")
}
