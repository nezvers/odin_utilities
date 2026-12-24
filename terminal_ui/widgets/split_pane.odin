package widgets

import "core:math"
import "core:testing"
import tui ".."

SplitDirection :: enum u8 {
    HORIZONTAL,                                          // side by side, a vertical divider
    VERTICAL,                                            // stacked, a horizontal divider
}

// How the space is shared, kept across frames and window resizes. `ratio` is the share of the first pane in the room left after the divider,
// 0..1; a zero state starts as an even split.
SplitState :: struct {
    ratio: f64,
    started: bool,                                       // the zero ratio has been replaced by the initial one
}

SplitOptions :: struct {
    min_first, min_second: int,                          // the fewest cells each pane keeps
    max_first, max_second: int,                          // the most cells each pane gets; 0: no limit
    step: int,                                           // cells one key moves the divider; 0: 1
    // The ends of the divider join the lines just outside `area` (the border of the box it is in, the divider of another split) with ┬ ┴ ├ ┤ and
    // their double and heavy kin. Cells that are not a straight line, a title or a corner, are left alone. Draw the box first.
    join: bool,
    name: string,                                        // what the divider is called in the access list; "": "divider"
}

// Two panes side by side (.HORIZONTAL) or stacked (.VERTICAL) with a one cell divider between them, which the mouse drags and a double click
// puts back in the middle. The divider takes the keyboard focus like any widget (put `state` in the focus order): then Left Right (Up Down when
// stacked) move it by a step, Shift by ten steps, and Home End to its ends. Pressing it does not take the focus, so the widget you were using
// keeps it. When the area cannot fit both minimums, the first pane's wins.
// Returns the two panes, without the divider; call it before drawing them so it sees a press on the divider first.
//
//   files, preview := SplitPane(ui, area, .HORIZONTAL, &split, {min_first = 12, min_second = 20})
SplitPane :: proc(ui: ^Ui, area: tui.Rect, direction: SplitDirection, state: ^SplitState, options: SplitOptions = {}) -> (first: tui.Rect, second: tui.Rect) {
    if !state.started {
        if state.ratio == 0 {
            state.ratio = 0.5
        }
        state.started = true
    }
    state.ratio = clamp(state.ratio, 0, 1) if !math.is_nan(state.ratio) else 0.5
    horizontal: bool = direction == .HORIZONTAL
    start: int = area.x if horizontal else area.y
    total: int = area.width if horizontal else area.height
    cross: int = area.height if horizontal else area.width
    if total < 1 || cross < 1 {
        return area, {area.x, area.y, 0, 0}
    }
    room: int = total - 1                                // the divider takes one cell

    // Where the divider may go: the length of the first pane, between low and high.
    low: int = max(options.min_first, 0)
    if options.max_second > 0 {
        low = max(low, room - options.max_second)
    }
    high: int = room - max(options.min_second, 0)
    if options.max_first > 0 {
        high = min(high, options.max_first)
    }
    length: int = SplitPlace(int(math.round(state.ratio * f64(room))), low, high, room)

    step: int = options.step if options.step > 0 else 1
    back, forth: tui.KeyCode = .LEFT, .RIGHT
    if !horizontal {
        back, forth = .UP, .DOWN
    }
    keys: EventIter
    for key, index in UiNextKey(ui, state, &keys) {
        by: int = step * (10 if .SHIFT in key.modifiers else 1)
        switch {
        case key.code == back:
            length = SplitMove(state, length - by, low, high, room)
        case key.code == forth:
            length = SplitMove(state, length + by, low, high, room)
        case key.code == .HOME:
            length = SplitMove(state, low, low, high, room)
        case key.code == .END:
            length = SplitMove(state, high, low, high, room)
        case:
            continue
        }
        UiConsume(ui, index)
    }

    divider: tui.Rect = {start + length, area.y, 1, area.height} if horizontal else {area.x, start + length, area.width, 1}
    mice: EventIter
    for mouse, index in UiNextMouse(ui, state, divider, &mice) {
        at: int = (mouse.x if horizontal else mouse.y) - start
        #partial switch mouse.kind {
        case .PRESS:
            if mouse.button != .LEFT {
                continue
            }
            if mouse.clicks == 2 {
                length = SplitMove(state, room / 2, low, high, room)
            }
            ui.active = state
        case .DRAG:
            if ui.active != state {
                continue
            }
            length = SplitMove(state, at, low, high, room)
        case .RELEASE:
            if ui.active != state {
                continue
            }
            ui.active = nil
        case:
            continue
        }
        UiConsume(ui, index)
    }

    if horizontal {
        first = {area.x, area.y, length, area.height}
        divider = {area.x + length, area.y, 1, area.height}
        second = {divider.x + 1, area.y, room - length, area.height}
    } else {
        first = {area.x, area.y, area.width, length}
        divider = {area.x, area.y + length, area.width, 1}
        second = {area.x, divider.y + 1, area.width, room - length}
    }

    // No role fits a divider; the share of the first pane is its `value`.
    UiAccess(ui, {role = .OTHER, name = options.name if options.name != "" else "divider", rect = divider, value = f32(state.ratio), focusable = true, focused = UiFocused(ui, state)})
    _, _, hot := UiHover(ui, state, divider)
    glyph: rune = '│' if horizontal else '─'
    style: tui.Style = ui.theme.border
    switch {
    case ui.active == state || UiFocused(ui, state):
        glyph, style = '┃' if horizontal else '━', ui.theme.border_focused
    case hot:
        style = StylePatch(style, ui.theme.hover)
    }
    for offset in 0 ..< cross {
        if horizontal {
            tui.TuiPut(ui.t, divider.x, divider.y + offset, glyph, style)
        } else {
            tui.TuiPut(ui.t, divider.x + offset, divider.y, glyph, style)
        }
    }
    if options.join {
        heavy: bool = glyph != '│' && glyph != '─'
        ends: [2][2]int = {{divider.x, area.y - 1}, {divider.x, area.y + area.height}}
        if !horizontal {
            ends = {{area.x - 1, divider.y}, {area.x + area.width, divider.y}}
        }
        for end, which in ends {
            if !tui.TuiRectContains(tui.TuiScreenRect(ui.t), end.x, end.y) {
                continue
            }
            cell: tui.Cell = tui.TuiCellAt(ui.t, end.x, end.y)
            if junction, ok := SplitJunction(tui.TuiCharacter(cell), which == 1, horizontal, heavy); ok {
                tui.TuiPut(ui.t, end.x, end.y, junction, StylePatch({fg = cell.style.fg, bg = cell.style.bg}, style))
            }
        }
    }
    return
}

@(private)
SplitPlace :: proc(length: int, low: int, high: int, room: int) -> int {
    return clamp(max(min(length, high), low), 0, room)
}

// Puts the divider at `length` (as far as the limits allow), remembers it as the ratio, and returns where it is.
@(private)
SplitMove :: proc(state: ^SplitState, length: int, low: int, high: int, room: int) -> int {
    at: int = SplitPlace(length, low, high, room)
    state.ratio = f64(at) / f64(room) if room > 0 else 0.5
    return at
}

@(private)
SplitJunctionKind :: struct {
    line: rune,
    light: [2]rune,
    heavy: [2]rune,
}

// The junctions where the divider ends on the line `on` (a border of the box, or another divider): the first of each pair is the top (left)
// end, the second the bottom (right) one.
@(private, rodata)
SPLIT_ACROSS := [3]SplitJunctionKind {                   // the divider is vertical; it ends on horizontal lines
    {'─', {'┬', '┴'}, {'┰', '┸'}},
    {'═', {'╤', '╧'}, {'╤', '╧'}},
    {'━', {'┯', '┷'}, {'┳', '┻'}},
}

@(private, rodata)
SPLIT_ALONG := [3]SplitJunctionKind {                    // the divider is horizontal; it ends on vertical lines
    {'│', {'├', '┤'}, {'┝', '┥'}},
    {'║', {'╟', '╢'}, {'╟', '╢'}},
    {'┃', {'┠', '┨'}, {'┣', '┫'}},
}

// The junction for a divider that ends on `on`; false when `on` is not a straight line across the end of the divider (a title, a corner).
@(private)
SplitJunction :: proc(on: rune, last: bool, horizontal: bool, heavy: bool) -> (junction: rune, ok: bool) {
    kinds: []SplitJunctionKind = SPLIT_ACROSS[:] if horizontal else SPLIT_ALONG[:]
    for kind in kinds {
        if on == kind.line {
            return (kind.heavy if heavy else kind.light)[int(last)], true
        }
    }
    return 0, false
}

@(test)
SplitPaneTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 8)
    defer UiRigDestroy(rig)
    state: SplitState

    // an even split of 21 cells: 10, the divider, 10; the divider is a line in the border color
    UiRigBegin(rig)
    first, second := SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state)
    UiRigEnd(rig)
    testing.expect_value(t, first, tui.Rect{0, 0, 10, 4})
    testing.expect_value(t, second, tui.Rect{11, 0, 10, 4})
    testing.expect_value(t, UiRigRow(rig, 0), "          │")
    testing.expect_value(t, UiRigRow(rig, 3), "          │")
    testing.expect_value(t, UiRigCell(rig, 10, 2).style.fg, rig.ui.theme.border.fg)

    // stacked: the same on rows
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 6, 5}, .VERTICAL, &state)
    UiRigEnd(rig)
    testing.expect_value(t, first, tui.Rect{0, 0, 6, 2})
    testing.expect_value(t, second, tui.Rect{0, 3, 6, 2})
    testing.expect_value(t, UiRigRow(rig, 2), "──────")

    // dragging the divider moves it; the focus is not taken; the ratio survives a resize
    state = {}
    UiRigMouse(rig, .PRESS, 10, 1)
    UiRigMouse(rig, .DRAG, 5, 1)
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 5)
    testing.expect_value(t, second.width, 15)
    testing.expect(t, rig.ui.active == &state && !UiFocused(&rig.ui, &state))
    testing.expect_value(t, UiRigCell(rig, 5, 0).character, '┃')
    UiRigMouse(rig, .RELEASE, 5, 1)
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 41, 4}, .HORIZONTAL, &state)
    UiRigEnd(rig)
    testing.expect(t, rig.ui.active == nil)
    testing.expect_value(t, first.width, 10)             // 5 of 20 is a quarter: 10 of 40
    testing.expect_value(t, second.width, 30)

    // a double click puts it back in the middle; a press elsewhere does nothing
    UiRigMouse(rig, .PRESS, 3, 1)
    UiRigBegin(rig)
    first, _ = SplitPane(&rig.ui, {0, 0, 41, 4}, .HORIZONTAL, &state)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 10)
    UiRigMouse(rig, .PRESS, 10, 1)
    UiRigMouse(rig, .RELEASE, 10, 1)
    UiRigMouse(rig, .PRESS, 10, 1)
    UiRigBegin(rig)
    first, _ = SplitPane(&rig.ui, {0, 0, 41, 4}, .HORIZONTAL, &state)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 20)

    // keys while focused: by a step, ten with Shift, to the ends, always inside the minimums
    state = {}
    options: SplitOptions = {min_first = 4, min_second = 6, step = 2}
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .RIGHT)
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 14)
    UiRigKey(rig, .RIGHT, modifiers = {.SHIFT})
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 14)             // 34 would pass the right minimum: the end is 20 - 6 = 14
    testing.expect_value(t, second.width, 6)
    UiRigKey(rig, .HOME)
    UiRigBegin(rig)
    first, _ = SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 4)
    UiRigKey(rig, .END)
    UiRigKey(rig, .UP)                                   // the wrong axis: left for the program
    UiRigBegin(rig)
    first, _ = SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 14)
    it: EventIter
    rest, more := UiUnhandled(&rig.ui, &it)
    testing.expect(t, more && rest.(tui.Key).code == .UP)
    testing.expect_value(t, UiRigCell(rig, 14, 0).character, '┃')                     // focused

    // limits: a maximum for either pane; a minimum that does not fit gives way to the first pane's
    state = {ratio = 0.9}
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state, {max_first = 12})
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 12)
    state = {ratio = 0.1}
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 21, 4}, .HORIZONTAL, &state, {max_second = 12})
    UiRigEnd(rig)
    testing.expect_value(t, second.width, 12)
    state = {}
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 11, 4}, .HORIZONTAL, &state, {min_first = 8, min_second = 8})
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 8)
    testing.expect_value(t, second.width, 2)

    // the ends of the divider join the border of a box around it (no focus, no drag: the plain divider)
    state = {}
    UiFocus(&rig.ui, nil)
    rig.ui.active = nil
    UiRigBegin(rig)
    inner := Box(&rig.ui, {0, 0, 13, 6})
    SplitPane(&rig.ui, inner, .HORIZONTAL, &state, {join = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "╭─────┬─────╮")
    testing.expect_value(t, UiRigRow(rig, 5), "╰─────┴─────╯")
    testing.expect_value(t, UiRigRow(rig, 2), "│     │     │")
    testing.expect_value(t, UiRigCell(rig, 6, 0).style.fg, rig.ui.theme.border.fg)
    // a stacked divider joins the sides; a corner (not a straight line) is left alone
    UiRigBegin(rig)
    inner = Box(&rig.ui, {0, 0, 7, 7})
    SplitPane(&rig.ui, inner, .VERTICAL, &state, {join = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "├─────┤")
    UiRigBegin(rig)
    SplitPane(&rig.ui, {0, 0, 7, 3}, .HORIZONTAL, &state, {join = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 3, 0).character, '│')

    // no room: the whole area is the first pane
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 0, 4}, .HORIZONTAL, &state)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 0)
    testing.expect_value(t, second.width, 0)
    UiRigBegin(rig)
    first, second = SplitPane(&rig.ui, {0, 0, 1, 4}, .HORIZONTAL, &state)
    UiRigEnd(rig)
    testing.expect_value(t, first.width, 0)
    testing.expect_value(t, second.width, 0)
    testing.expect_value(t, UiRigRow(rig, 0), "│")
}

@(test)
SplitPaneScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        split: SplitState,
        go: ButtonState,
        pressed: int,
        first, second: tui.Rect,
    }
    program: ^Program = new(Program)
    defer free(program)
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 5)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        program.first, program.second = SplitPane(ui, {0, 0, 21, 4}, .HORIZONTAL, &program.split, {name = "Panes"})
        program.pressed += int(Button(ui, {program.second.x, 1, 4, 1}, "Go", &program.go))
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            divider, ok := UiElementRect(c.ui, "Panes")
            node, found := UiAccessFind(c.ui, .OTHER, "Panes")
            return ok && found && divider == tui.Rect{10, 0, 1, 4} && node.value == 0.5 && node.focusable && !node.focused
        }, "the divider lists itself where it is, the share is its value"),
        Drag(10, 1, 5, 1, 3),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            divider, _ := UiElementRect(c.ui, "Panes")
            program: ^Program = cast(^Program)c.data
            return divider.x == 5 && program.first.width == 5 && program.second.x == 6 && RowHas(c, 0, "     │")
        }, "dragging the divider moved it and the panes"),
        // the controls of a pane follow it: the button is found where the pane now is
        ClickOn(.BUTTON, "Go"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).pressed == 1 }, "the button in the second pane was clicked"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
