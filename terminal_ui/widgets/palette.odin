package widgets

import "core:slice"
import "core:testing"
import tui ".."

// A command palette: a modal search box over a list of commands near the top of the screen. Typing ranks the commands with `FuzzyScore` as you
// go (in their order while the query is empty), the matched characters wear theme.match.

PALETTE_WIDTH_DEFAULT :: 60
PALETTE_ROWS_DEFAULT :: 10

PaletteMatch :: struct {
    index: int,                                          // into the items
    score: int,
}

// The caller's memory: `PaletteInit` takes the bytes of the query and the room for the ranked matches.
PaletteState :: struct {
    open: bool,                                          // showing: PaletteOpen sets it; Esc, a click outside or a choice clear it
    query: TextInputState,
    selected: int,                                       // the highlighted match (a position in the ranked matches)
    offset: int,                                         // the first match shown
    restore: rawptr,                                     // the focus to give back on closing
    // The matches of the last frame, best first. With more matches than `len(matches)` only the first ones in item order take part.
    matches: []PaletteMatch,
    match_count: int,
}

PaletteOptions :: struct {
    title: string,                                       // markup on the border (default "Commands")
    placeholder: string,                                 // in the empty query (default "Type a command…")
    hints: []string,                                     // parallel to the items, drawn on the right in muted: the key bindings
    width: int,                                          // of the box (default PALETTE_WIDTH_DEFAULT, at most the screen less 4)
    max_rows: int,                                       // matches shown at once (default PALETTE_ROWS_DEFAULT); the rest scroll
}

PaletteInit :: proc(state: ^PaletteState, query: []u8, matches: []PaletteMatch) {
    state^ = {matches = matches}
    TextInputInit(&state.query, query)
}

// What is typed.
PaletteQuery :: proc(state: ^PaletteState) -> string {
    return TextInputText(&state.query)
}

// Opens the palette with an empty query and the focus; the focus goes back to where it was when it closes.
PaletteOpen :: proc(ui: ^Ui, state: ^PaletteState) {
    if state.open {
        return
    }
    state.open = true
    TextInputSet(&state.query, "")
    state.selected, state.offset = 0, 0
    state.restore = ui.focus
    UiFocus(ui, &state.query)
}

// Draws the palette while it is open (draw it last, after everything it covers) and returns the index into `items` of the command run this
// frame: Enter or a click on a row. Keys: typing, Up Down (Ctrl+P Ctrl+N), PageUp PageDown, Esc or a click outside closes. The query has the
// keys of a `TextInput`. The screen too small for the box (under 14 by 5 cells) draws nothing and keeps the keys.
//
//   if Key(ctrl_p) { PaletteOpen(&ui, &palette) }
//   ...
//   if index, ok := Palette(&ui, commands, &palette); ok { Run(index) }
Palette :: proc(ui: ^Ui, items: []string, state: ^PaletteState, options: PaletteOptions = {}) -> (chosen: int, ok: bool) {
    if !state.open {
        return -1, false
    }
    ModalBegin(ui, &state.open)
    UiFocus(ui, &state.query)

    // The keys first: the query decides the matches, and they the height.
    max_rows: int = options.max_rows if options.max_rows > 0 else PALETTE_ROWS_DEFAULT
    page: int = max(max_rows - 1, 1)
    enter: bool
    for event, index in ui.events {
        if ui.handled[index] {
            continue
        }
        used: bool = true
        #partial switch value in event {
        case tui.Key:
            switch {
            case value.code == .UP, value.code == .CHARACTER && value.character == 'p' && value.modifiers == {.CTRL}:
                state.selected -= 1
            case value.code == .DOWN, value.code == .CHARACTER && value.character == 'n' && value.modifiers == {.CTRL}:
                state.selected += 1
            case value.code == .PAGE_UP:
                state.selected -= page
            case value.code == .PAGE_DOWN:
                state.selected += page
            case value.code == .ENTER:
                enter = true
            case value.code == .ESCAPE, value.code == .TAB:
                used = false                             // Esc is the modal's; Tab goes nowhere
            case:
                edited: bool
                used, edited = EditKey(ui, &state.query.edit, value)
                if edited {
                    state.selected, state.offset = 0, 0
                }
            }
        case tui.Paste:
            if EditPaste(&state.query.edit, ListFirstLine(value.text), false) {
                state.selected, state.offset = 0, 0
            }
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
        }
    }
    PaletteRank(items, state)
    count: int = state.match_count

    screen: tui.Rect = tui.TuiScreenRect(ui.t)
    width: int = min(options.width if options.width > 0 else PALETTE_WIDTH_DEFAULT, screen.width - 4)
    height: int = min(clamp(count, 1, max_rows) + 4, screen.height - 2)   // border, query, rule
    if width < 10 || height < 5 {
        return -1, false
    }
    area: tui.Rect = {screen.x + (screen.width - width) / 2, screen.y + max(screen.height / 6, 1), width, height}
    area.y = min(area.y, screen.y + screen.height - height)
    field: tui.Rect = {area.x + 2, area.y + 1, area.width - 3, 1}
    rule: tui.Rect = {area.x + 1, area.y + 2, area.width - 2, 1}
    rows: tui.Rect = {area.x + 1, area.y + 3, area.width - 2, area.height - 4}
    state.selected = clamp(state.selected, 0, max(count - 1, 0))
    if state.selected < state.offset {
        state.offset = state.selected
    }
    if state.selected >= state.offset + rows.height {
        state.offset = state.selected - rows.height + 1
    }
    state.offset = clamp(state.offset, 0, max(count - rows.height, 0))

    // What closes it is decided before drawing, so the frame that closes it does not show it: Esc, a press outside, a press on a row (which
    // runs it) or Enter. The wheel scrolls.
    run: int = -1
    for event, index in ui.events {
        if ui.handled[index] || !state.open {
            continue
        }
        #partial switch value in event {
        case tui.Key:
            if value.code != .ESCAPE {
                continue
            }
            state.open = false
        case tui.Mouse:
            switch {
            case !tui.TuiRectContains(area, value.x, value.y):
                if value.kind == .PRESS {
                    state.open = false
                }
            case !tui.TuiRectContains(rows, value.x, value.y):
                continue                                 // the field's
            case value.kind == .PRESS && value.button == .LEFT:
                if row: int = state.offset + value.y - rows.y; row < count {
                    run = row
                }
            case value.kind == .WHEEL_UP:
                state.offset = max(state.offset - LIST_WHEEL_STEP, 0)
            case value.kind == .WHEEL_DOWN:
                state.offset = clamp(state.offset + LIST_WHEEL_STEP, 0, max(count - rows.height, 0))
            case:
                continue
            }
        case:
            continue
        }
        UiConsume(ui, index)
    }
    if enter && count > 0 {
        run = state.selected
    }
    if run >= 0 {
        chosen = state.matches[run].index
        PaletteClose(ui, state)
        return chosen, true
    }
    if !state.open {
        PaletteClose(ui, state)
        return -1, false
    }

    title: string = options.title if options.title != "" else "Commands"
    ModalDraw(ui, area, &state.open, title)
    placeholder: string = options.placeholder if options.placeholder != "" else "Type a command…"
    TextInput(ui, field, &state.query, {placeholder = placeholder})

    for x in rule.x ..< rule.x + rule.width {
        tui.TuiPut(ui.t, x, rule.y, '─', ui.theme.border)
    }
    digits: [24]u8
    numbers: [24]u8
    total: string = ListCountText(numbers[:], digits[:], count, len(items))
    if TextCells(total) + 2 <= rule.width {
        TextDraw(ui.t, rule.x + rule.width - TextCells(total) - 1, rule.y, total, StylePatch(ui.theme.border, ui.theme.muted), TextCells(total))
    }
    if count == 0 {
        TextDraw(ui.t, rows.x + 1, rows.y, "no matches", ui.theme.muted, max(rows.width - 2, 0))
    }
    hot: int = -1
    if _, y, over := UiHover(ui, state, rows); over {
        hot = state.offset + y - rows.y
    }
    query: string = PaletteQuery(state)
    for position in state.offset ..< min(state.offset + rows.height, count) {
        UiAccess(ui, {role = .OPTION, name = items[state.matches[position].index], rect = {rows.x, rows.y + position - state.offset, rows.width, 1}, selected = position == state.selected})
        PaletteDrawRow(ui, {rows.x, rows.y + position - state.offset, rows.width, 1}, items, options.hints, state.matches[position].index,
            query, position == state.selected, position == hot)
    }
    return -1, false
}

@(private)
PaletteDrawRow :: proc(ui: ^Ui, row: tui.Rect, items: []string, hints: []string, index: int, query: string, selected: bool, hot: bool) {
    base: tui.Style = ui.theme.text
    match: tui.Style = ui.theme.match
    switch {
    case selected:
        tui.TuiFill(ui.t, row, ' ', ui.theme.selected)
        base = StylePatch(base, ui.theme.selected)
        match = StylePatch(ui.theme.selected, ui.theme.match)
    case hot:
        base = StylePatch(base, ui.theme.hover)
        tui.TuiFill(ui.t, row, ' ', base)
    }
    inside: tui.Rect = {row.x + 1, row.y, max(row.width - 2, 0), 1}
    if index < len(hints) && hints[index] != "" && inside.width > 2 {
        width: int = min(TextCells(hints[index]), row.width / 2)
        hint_style: tui.Style = base if selected else StylePatch(base, ui.theme.muted)
        pen: Pen = PenBegin(ui.t, {inside.x + inside.width - width, row.y, width, 1}, ui.glyphs[:], .ELLIPSIS, .RIGHT, hint_style)
        PenWrite(&pen, hints[index])
        PenFinish(&pen)
        inside.width -= width + 1
    }
    pen: Pen = PenBegin(ui.t, inside, ui.glyphs[:], .ELLIPSIS, .LEFT, base)
    if query == "" {
        PenWrite(&pen, items[index])
    } else {
        ListWriteHighlighted(&pen, items[index], query, match)
    }
    PenFinish(&pen)
}

@(private)
PaletteClose :: proc(ui: ^Ui, state: ^PaletteState) {
    state.open = false
    if UiFocused(ui, &state.query) {
        UiFocus(ui, state.restore)
    }
    state.restore = nil
}

// Ranks the items against the query into `state.matches`: best score first, ties (and every item for an empty query) in item order.
@(private)
PaletteRank :: proc(items: []string, state: ^PaletteState) {
    query: string = PaletteQuery(state)
    state.match_count = 0
    for item, index in items {
        if state.match_count == len(state.matches) {
            break
        }
        if score, found := FuzzyScoreOnly(item, query); found {
            state.matches[state.match_count] = {index, score}
            state.match_count += 1
        }
    }
    if query != "" {
        slice.stable_sort_by(state.matches[:state.match_count], proc(a: PaletteMatch, b: PaletteMatch) -> bool {
            return a.score > b.score
        })
    }
}

@(private)
FuzzyScoreOnly :: proc(text: string, query: string) -> (score: int, ok: bool) {
    score, _, ok = FuzzyScore(text, query)
    return
}

@(test)
PaletteScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        items: []string,
        state: PaletteState,
        query: [32]u8,
        matches: [8]PaletteMatch,
        runs: [4]int,
        run_count: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.items = {"Open File", "Save File", "Save All", "Git Commit", "Close Window", "Quit"}
    PaletteInit(&program.state, program.query[:], program.matches[:])

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if !program.state.open && program.run_count < 2 {
            PaletteOpen(ui, &program.state)
        }
        if index, ok := Palette(ui, program.items, &program.state); ok {
            program.runs[program.run_count] = index
            program.run_count += 1
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 16)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            return ThingShown(c, .OPTION, "Open File") && ThingShown(c, .OPTION, "Quit") && IsFocused(c, .TEXT_FIELD, "")
        }, "the commands are listed and the query has the focus"),
        Type("sa"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            first, _ := UiAccessFind(c.ui, .OPTION, "Save File")
            return first.selected && ThingShown(c, .OPTION, "Save All") && !ThingShown(c, .OPTION, "Quit")
        }, "typing narrows the commands, the first is selected"),
        ClickOn(.OPTION, "Save All"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.run_count == 1 && program.runs[0] == 2
        }, "a click on a command runs it"),
        Type("qu"),
        Key(.ENTER),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.run_count == 2 && program.runs[1] == 5 && !ThingShown(c, .OPTION, "Quit")
        }, "typing and Enter run the best match and close the palette"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
PaletteTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 16)
    defer UiRigDestroy(rig)

    items: []string = {"Open File", "Save File", "Save All", "Git Commit", "Close Window", "Quit"}
    hints: []string = {"Ctrl+O", "Ctrl+S", "", "", "", "Ctrl+Q"}
    query: [32]u8
    matches: [8]PaletteMatch
    state: PaletteState
    PaletteInit(&state, query[:], matches[:])
    outside: int                                         // a widget under the palette
    frame :: proc(rig: ^UiRig, items: []string, state: ^PaletteState, hints: []string) -> (int, bool) {
        UiRigBegin(rig)
        tui.TuiText(&rig.screen, 0, 0, "the program under the palette", {})
        chosen, ok := Palette(&rig.ui, items, state, {hints = hints})
        UiRigEnd(rig)
        return chosen, ok
    }

    // closed: nothing drawn
    _, ok := frame(rig, items, &state, hints)
    testing.expect(t, !ok)
    testing.expect_value(t, UiRigRow(rig, 0), "the program under the palette")

    // open: query row, rule with the count, the commands in their order
    UiFocus(&rig.ui, &outside)
    PaletteOpen(&rig.ui, &state)
    testing.expect(t, UiFocused(&rig.ui, &state.query))
    frame(rig, items, &state, hints)
    testing.expect_value(t, UiRigRow(rig, 2), "  ╭ Commands ────────────────────────╮")
    testing.expect_value(t, UiRigRow(rig, 3), "  │ Type a command…                  │")
    testing.expect_value(t, UiRigRow(rig, 4), "  │──────────────────────────────6/6─│")
    testing.expect_value(t, UiRigRow(rig, 5), "  │ Open File                 Ctrl+O │")
    testing.expect_value(t, UiRigRow(rig, 10), "  │ Quit                      Ctrl+Q │")
    testing.expect_value(t, UiRigCell(rig, 4, 5).style.bg, tui.COLOR_CYAN)
    testing.expect_value(t, UiRigCell(rig, 4, 6).style.bg, tui.Color{})

    // typing ranks: "sa" finds both saves in their order, matched letters styled; the program under it gets no keys
    UiRigType(rig, "sa")
    frame(rig, items, &state, hints)
    testing.expect_value(t, PaletteQuery(&state), "sa")
    testing.expect_value(t, state.match_count, 2)
    testing.expect_value(t, UiRigRow(rig, 5), "  │ Save File                 Ctrl+S │")
    testing.expect_value(t, UiRigRow(rig, 6), "  │ Save All                         │")
    testing.expect_value(t, UiRigRow(rig, 7), "  ╰──────────────────────────────────╯")
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 4, 5).style.attrs || .UNDERLINE in UiRigCell(rig, 5, 5).style.attrs)
    testing.expect_value(t, matches[0].index, 1)
    testing.expect_value(t, matches[1].index, 2)

    // Down moves, Enter runs and closes it, the focus goes back
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .ENTER)
    chosen: int
    chosen, ok = frame(rig, items, &state, hints)
    testing.expect(t, ok)
    testing.expect_value(t, chosen, 2)
    testing.expect(t, !state.open)
    testing.expect(t, UiFocused(&rig.ui, &outside))
    testing.expect_value(t, UiRigRow(rig, 2), "")

    // reopened: the query is empty again; Backspace edits, Ctrl+N moves, a click on a row runs it
    PaletteOpen(&rig.ui, &state)
    frame(rig, items, &state, hints)
    testing.expect_value(t, PaletteQuery(&state), "")
    UiRigType(rig, "qz")
    UiRigKey(rig, .BACKSPACE)
    frame(rig, items, &state, hints)
    testing.expect_value(t, PaletteQuery(&state), "q")
    UiRigKey(rig, .BACKSPACE)
    UiRigKey(rig, .CHARACTER, 'n', {.CTRL})
    frame(rig, items, &state, hints)
    testing.expect_value(t, state.selected, 1)
    UiRigMouse(rig, .PRESS, 8, 7)
    chosen, ok = frame(rig, items, &state, hints)
    testing.expect(t, ok)
    testing.expect_value(t, chosen, 2)

    // no match: a note, Enter does nothing; Esc closes without a choice
    PaletteOpen(&rig.ui, &state)
    frame(rig, items, &state, hints)
    UiRigType(rig, "zzz")
    frame(rig, items, &state, hints)
    testing.expect_value(t, UiRigRow(rig, 5), "  │ no matches                       │")
    UiRigKey(rig, .ENTER)
    _, ok = frame(rig, items, &state, hints)
    testing.expect(t, !ok && state.open)
    UiRigKey(rig, .ESCAPE)
    _, ok = frame(rig, items, &state, hints)
    testing.expect(t, !ok && !state.open)

    // a click outside closes it without running anything
    PaletteOpen(&rig.ui, &state)
    frame(rig, items, &state, hints)
    UiRigMouse(rig, .PRESS, 0, 15)
    _, ok = frame(rig, items, &state, hints)
    testing.expect(t, !ok && !state.open)

    // a small match buffer cuts the matches; a paste filters; the screen too small draws nothing and keeps it open
    small: [2]PaletteMatch
    short: PaletteState
    PaletteInit(&short, query[:], small[:])
    PaletteOpen(&rig.ui, &short)
    UiRigPush(rig, tui.Paste{text = "e\nignored"})
    frame(rig, items, &short, nil)
    testing.expect_value(t, PaletteQuery(&short), "e")
    testing.expect_value(t, short.match_count, 2)
    tiny: ^UiRig = new(UiRig)
    defer free(tiny)
    UiRigInit(tiny, 12, 4)
    defer UiRigDestroy(tiny)
    PaletteOpen(&tiny.ui, &short)
    UiRigBegin(tiny)
    _, ok = Palette(&tiny.ui, items, &short)
    UiRigEnd(tiny)
    testing.expect(t, !ok && short.open)
    testing.expect_value(t, UiRigRow(tiny, 1), "")
}
