package widgets

import "core:testing"
import tui ".."

// A dropdown: a closed field showing the chosen item and a list of the options that opens under it (above it when there is more room there),
// over every other widget (`UiOverlay`). Menus and the date picker open their popups the same way and use the helpers at the end of this part.

SELECT_ROWS_DEFAULT :: 8

SelectState :: struct {
    selected: int,                                       // index of the chosen item
    open: bool,                                          // the options are showing
    highlight: int,                                      // the option under the cursor while open
    offset: int,                                         // the first option shown while open
    // What the overlay needs, kept from the frame it is drawn in (the slice is the caller's).
    items: []string,
    popup: tui.Rect,
    markup: bool,
}

SelectOptions :: struct {
    max_rows: int,                                       // options shown at once (default SELECT_ROWS_DEFAULT); the rest scroll
    markup: bool,                                        // items are markup instead of plain text
    name: string,                                        // the label of the field for `UiAccess`
}

// A closed field with the chosen item. Enter, Space (while focused) or a click open the options; while open they take every event of the
// frame: Up Down (or k j), PageUp PageDown, Home End move, Enter, Space or a click on an option choose it, the wheel scrolls, Esc or a click
// anywhere else closes. Returns true when the choice changed. `state.selected` stays in range of `items`; no items or no room draws nothing.
//
//   cities: []string = {"Baku", "Ganja", "Sheki"}
//   if Select(&ui, row, cities, &city) { ... cities[city.selected] ... }
Select :: proc(ui: ^Ui, area: tui.Rect, items: []string, state: ^SelectState, options: SelectOptions = {}) -> (changed: bool) {
    count: int = len(items)
    old: int = state.selected
    state.selected = clamp(state.selected, 0, max(count - 1, 0))
    if area.width <= 0 || area.height <= 0 || count == 0 {
        state.open = false
        return state.selected != old
    }
    max_rows: int = options.max_rows if options.max_rows > 0 else SELECT_ROWS_DEFAULT
    popup: tui.Rect = SelectPlace(tui.TuiScreenRect(ui.t), area, area.width, min(count, max_rows) + 2)
    rows: tui.Rect = SelectInside(ui, popup)

    if SelectHeld(ui, &state.open) {
        SelectPopupInput(ui, state, rows, count)
    } else {
        was_open: bool = state.open
        key_it: EventIter
        for key, index in UiNextKey(ui, state, &key_it) {
            if key.code == .ENTER || (key.code == .CHARACTER && key.character == ' ' && key.modifiers == {}) {
                state.open = true
                UiConsume(ui, index)
            }
        }
        mouse_it: EventIter
        for mouse, index in UiNextMouse(ui, nil, area, &mouse_it) {
            if mouse.kind == .PRESS && mouse.button == .LEFT {
                UiFocus(ui, state)
                state.open = !state.open
                UiConsume(ui, index)
            }
        }
        if state.open && !was_open {
            state.highlight = state.selected
            state.offset = state.selected - rows.height / 2
        }
    }
    state.highlight = clamp(state.highlight, 0, count - 1)
    state.offset = clamp(state.offset, 0, max(count - rows.height, 0))

    SelectDrawField(ui, area, state, items[state.selected], options.markup)
    UiAccess(ui, {role = .COMBO_BOX, name = options.name, text = items[state.selected], rect = area, focusable = true, focused = UiFocused(ui, state), open = state.open})

    if state.open {
        UiPopup(ui, &state.open)
        state.items, state.popup, state.markup = items, popup, options.markup
        UiOverlay(ui, SelectOverlay, state, &state.open)
    }
    return state.selected != old
}

// The closed field: a button colored box, the text with an ellipsis, the arrow.
@(private)
SelectDrawField :: proc(ui: ^Ui, area: tui.Rect, state: ^SelectState, text: string, markup: bool) {
    _, _, hot := UiHover(ui, state, area)
    style: tui.Style = ui.theme.button
    switch {
    case state.open || UiFocused(ui, state):
        style = ui.theme.button_focused
    case hot:
        style = StylePatch(style, ui.theme.hover)
    }
    tui.TuiFill(ui.t, area, ' ', style)
    y: int = area.y + (area.height - 1) / 2
    pen: Pen = PenBegin(ui.t, {area.x + 1, y, max(area.width - 3, 0), 1}, ui.glyphs[:], .ELLIPSIS, .LEFT, style)
    if markup {
        PenMarkup(&pen, text)
    } else {
        PenWrite(&pen, text)
    }
    PenFinish(&pen)
    if area.width >= 3 {
        tui.TuiPut(ui.t, area.x + area.width - 2, y, '▴' if state.open else '▾', style)
    }
}

@(private)
SelectOverlay :: proc(ui: ^Ui, data: rawptr) {
    state: ^SelectState = (^SelectState)(data)
    inner: tui.Rect = Box(ui, state.popup, "", {focused = true, fill = ui.theme.modal})
    DrawRows(ui, inner, state.items, state.highlight, state.offset, ui.theme.selected, {
        marker = " ",
        markup = state.markup,
        hot = PopupHot(ui, inner, state.offset),
        access = AccessRole.OPTION,
    })
}

// One frame of input for an open select. It takes every event; the ones after the one that closes it are dropped with it.
@(private)
SelectPopupInput :: proc(ui: ^Ui, state: ^SelectState, rows: tui.Rect, count: int) {
    page: int = max(rows.height - 1, 1)
    top: int = max(count - rows.height, 0)
    for event, index in ui.popup_events {
        defer ui.handled_store[index] = true
        if !state.open {
            continue
        }
        moved: bool
        #partial switch value in event {
        case tui.Key:
            moved = true
            #partial switch value.code {
            case .UP:
                state.highlight -= 1
            case .DOWN:
                state.highlight += 1
            case .PAGE_UP:
                state.highlight -= page
            case .PAGE_DOWN:
                state.highlight += page
            case .HOME:
                state.highlight = 0
            case .END:
                state.highlight = count - 1
            case .ENTER:
                state.selected = clamp(state.highlight, 0, count - 1)
                state.open = false
            case .ESCAPE:
                state.open = false
            case .CHARACTER:
                switch {
                case value.character == 'k' && value.modifiers == {}:
                    state.highlight -= 1
                case value.character == 'j' && value.modifiers == {}:
                    state.highlight += 1
                case value.character == ' ' && value.modifiers == {}:
                    state.selected = clamp(state.highlight, 0, count - 1)
                    state.open = false
                }
            }
        case tui.Mouse:
            inside: bool = tui.TuiRectContains(rows, value.x, value.y)
            row: int = state.offset + value.y - rows.y
            #partial switch value.kind {
            case .PRESS:
                if inside && value.button == .LEFT && row < count {
                    state.selected = row
                }
                state.open = false                       // a pick, or a click anywhere else
            case .MOVE, .DRAG:
                if inside {
                    state.highlight = min(row, count - 1)
                }
            case .WHEEL_UP, .WHEEL_DOWN:
                state.offset += LIST_WHEEL_STEP if value.kind == .WHEEL_DOWN else -LIST_WHEEL_STEP
                state.offset = clamp(state.offset, 0, top)
            }
        }
        if state.open && moved {
            state.highlight = clamp(state.highlight, 0, count - 1)
            if state.highlight < state.offset {
                state.offset = state.highlight
            }
            if state.highlight >= state.offset + rows.height {
                state.offset = state.highlight - rows.height + 1
            }
        }
    }
}

// ---- helpers of every popup (select, menu, date picker) ----------------------------------------------------------------------------------------------------

// A popup is open and was open when the frame began: it holds all events of the frame (`ui.popup_events`), and the ones it handles are marked
// in `ui.handled_store`.
@(private)
SelectHeld :: proc(ui: ^Ui, open: ^bool) -> bool {
    return open^ && ui.popup == open
}

// Where a popup of `width` by `height` for `field` goes: under it when it fits or there is more room below than above, else above it; from the
// left edge of the field, shifted to stay on the screen and cut to the room there is.
@(private)
SelectPlace :: proc(screen: tui.Rect, field: tui.Rect, width: int, height: int) -> tui.Rect {
    w: int = min(width, screen.width)
    below: int = max(screen.y + screen.height - (field.y + field.height), 0)
    above: int = max(field.y - screen.y, 0)
    x: int = clamp(field.x, screen.x, screen.x + screen.width - w)
    if below >= height || below >= above {
        return {x, field.y + field.height, w, min(height, below)}
    }
    h: int = min(height, above)
    return {x, field.y - h, w, h}
}

// The area inside the border of a popup (the whole popup when the theme has no border).
@(private)
SelectInside :: proc(ui: ^Ui, popup: tui.Rect) -> tui.Rect {
    if ui.theme.border_kind == .NONE {
        return popup
    }
    return {popup.x + 1, popup.y + 1, max(popup.width - 2, 0), max(popup.height - 2, 0)}
}

// The row of `rows` the pointer is over (as a position from the first item), for the popups that draw after the frame's widgets.
@(private)
PopupHot :: proc(ui: ^Ui, rows: tui.Rect, offset: int) -> Maybe(int) {
    if UiPointerFree(ui) && tui.TuiRectContains(rows, ui.pointer.x, ui.pointer.y) {
        return offset + ui.pointer.y - rows.y
    }
    return nil
}

@(test)
SelectScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        cities: []string,
        state: SelectState,
        changes: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.cities = {"Baku", "Ganja", "Sheki", "Lankaran"}

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if Select(ui, {2, 1, 14, 1}, program.cities, &program.state, {name = "city"}) {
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
            node, ok := UiAccessFind(c.ui, .COMBO_BOX, "city")
            return ok && node.text == "Baku" && !node.open && !ThingShown(c, .OPTION, "Ganja")
        }, "a closed select lists only its field"),
        ClickOn(.COMBO_BOX, "city"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .COMBO_BOX, "city")
            baku, _ := UiAccessFind(c.ui, .OPTION, "Baku")
            return ok && node.open && node.focused && baku.selected && ThingShown(c, .OPTION, "Lankaran")
        }, "an open select lists its options"),
        ClickOn(.OPTION, "Sheki"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            node, _ := UiAccessFind(c.ui, .COMBO_BOX, "city")
            return program.state.selected == 2 && program.changes == 1 && !node.open && node.text == "Sheki" && !ThingShown(c, .OPTION, "Ganja")
        }, "choosing an option by name changes the select and closes it"),
        Key(.ENTER),
        Wait(1),
        Key(.DOWN),
        Key(.ENTER),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .COMBO_BOX, "city")
            return (cast(^Program)c.data).state.selected == 3 && node.text == "Lankaran" && TextShown(c, 0, "Lankaran")
        }, "Enter opens, Down and Enter choose"),
        Key(.ENTER),
        Wait(1),
        Key(.ESCAPE),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            return (cast(^Program)c.data).state.selected == 3 && !ThingShown(c, .OPTION, "Baku")
        }, "Escape closes without a choice"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
SelectTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 12)
    defer UiRigDestroy(rig)

    items: []string = {"Baku", "Ganja", "Sheki", "Lankaran", "Quba"}
    state: SelectState
    field: tui.Rect = {2, 1, 14, 1}
    below: int                                           // a widget under the popup
    frame :: proc(rig: ^UiRig, field: tui.Rect, items: []string, state: ^SelectState, options: SelectOptions = {}) -> bool {
        UiRigBegin(rig)
        tui.TuiText(&rig.screen, 0, 2, "row under the popup......", {})
        changed: bool = Select(&rig.ui, field, items, state, options)
        UiRigEnd(rig)
        return changed
    }

    // closed: the chosen item and the arrow
    testing.expect(t, !frame(rig, field, items, &state))
    testing.expect_value(t, UiRigRow(rig, 1), "   Baku       ▾")
    testing.expect_value(t, UiRigRow(rig, 2), "row under the popup......")

    // a click opens it; the options are drawn over the row under the field
    UiRigMouse(rig, .PRESS, 4, 1)
    frame(rig, field, items, &state)
    testing.expect(t, state.open)
    testing.expect(t, UiFocused(&rig.ui, &state))
    testing.expect_value(t, UiRigRow(rig, 1), "   Baku       ▴")
    testing.expect_value(t, UiRigRow(rig, 2), "ro╭────────────╮pup......")   // the popup covers the row under the field
    testing.expect_value(t, UiRigCell(rig, 2, 2).character, '╭')
    testing.expect_value(t, UiRigRow(rig, 3), "  │ Baku       │")
    testing.expect_value(t, UiRigRow(rig, 7), "  │ Quba       │")
    testing.expect_value(t, UiRigRow(rig, 8), "  ╰────────────╯")
    testing.expect_value(t, UiRigCell(rig, 4, 3).style.bg, tui.COLOR_CYAN)

    // the open popup takes the keys: Down moves the highlight, Enter chooses
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .DOWN)
    frame(rig, field, items, &state)
    testing.expect_value(t, state.highlight, 2)
    testing.expect_value(t, state.selected, 0)
    UiRigKey(rig, .ENTER)
    testing.expect(t, frame(rig, field, items, &state))
    testing.expect_value(t, state.selected, 2)
    testing.expect(t, !state.open)
    testing.expect_value(t, UiRigRow(rig, 1), "   Sheki      ▾")
    testing.expect_value(t, UiRigRow(rig, 3), "")

    // Esc closes without a change; keys when focused open it again (Enter, Space)
    UiRigKey(rig, .ENTER)
    frame(rig, field, items, &state)
    testing.expect(t, state.open)
    testing.expect_value(t, state.highlight, 2)
    UiRigKey(rig, .ESCAPE)
    testing.expect(t, !frame(rig, field, items, &state))
    testing.expect(t, !state.open)
    UiRigKey(rig, .CHARACTER, ' ')
    frame(rig, field, items, &state)
    testing.expect(t, state.open)

    // j and k move, the pointer moves the highlight, a click on an option chooses it
    UiRigType(rig, "jj")
    frame(rig, field, items, &state)
    testing.expect_value(t, state.highlight, 4)
    UiRigMouse(rig, .MOVE, 5, 4)
    frame(rig, field, items, &state)
    testing.expect_value(t, state.highlight, 1)
    UiRigMouse(rig, .PRESS, 5, 6)
    testing.expect(t, frame(rig, field, items, &state))
    testing.expect_value(t, state.selected, 3)
    testing.expect(t, !state.open)

    // a click anywhere else closes it and is not given to the widgets under it
    UiRigMouse(rig, .PRESS, 4, 1)
    frame(rig, field, items, &state)
    UiRigMouse(rig, .PRESS, 25, 10)
    UiRigBegin(rig)
    testing.expect_value(t, len(rig.ui.events), 0)
    Select(&rig.ui, field, items, &state)
    it: EventIter
    _, left := UiUnhandled(&rig.ui, &it)
    testing.expect(t, !left)
    UiRigEnd(rig)
    testing.expect(t, !state.open)
    _ = below

    // few rows: the options scroll, the highlight keeps in view
    state = {}
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .ENTER)
    frame(rig, field, items, &state, {max_rows = 2})
    UiRigKey(rig, .END)
    frame(rig, field, items, &state, {max_rows = 2})
    testing.expect_value(t, state.highlight, 4)
    testing.expect_value(t, state.offset, 3)
    testing.expect_value(t, UiRigRow(rig, 3), "  │ Lankaran   │")
    testing.expect_value(t, UiRigRow(rig, 4), "  │ Quba       │")
    UiRigMouse(rig, .WHEEL_UP, 5, 3)
    frame(rig, field, items, &state, {max_rows = 2})
    testing.expect_value(t, state.offset, 0)
    UiRigKey(rig, .ESCAPE)
    frame(rig, field, items, &state, {max_rows = 2})

    // near the bottom of the screen it opens upwards
    low: tui.Rect = {2, 10, 14, 1}
    state = {}
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .ENTER)
    frame(rig, low, items, &state)
    testing.expect(t, state.open)
    testing.expect_value(t, UiRigRow(rig, 3), "  ╭────────────╮")
    testing.expect_value(t, UiRigRow(rig, 9), "  ╰────────────╯")
    testing.expect_value(t, state.popup, tui.Rect{2, 3, 14, 7})
    UiRigKey(rig, .ESCAPE)
    frame(rig, low, items, &state)

    // an out of range choice is brought back; no items and no room close it
    state = {selected = 99}
    frame(rig, field, items, &state)
    testing.expect_value(t, state.selected, 4)
    state.open = true
    frame(rig, field, nil, &state)
    testing.expect(t, !state.open)
    state.open = true
    frame(rig, {0, 0, 0, 1}, items, &state)
    testing.expect(t, !state.open)

    // a field of two cells shows the text cut, no arrow
    state = {}
    frame(rig, {0, 0, 2, 1}, items, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "")
}

// Popups stack: the one that opened last has the events and is drawn on top, the one under it waits and takes over when the top one closes.
@(test)
SelectStackTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 12)
    defer UiRigDestroy(rig)

    items: []string = {"Baku", "Ganja", "Sheki", "Lankaran", "Quba"}
    first, second: SelectState
    first_field: tui.Rect = {2, 1, 14, 1}
    second_field: tui.Rect = {6, 3, 14, 1}                // its popup lies over the popup of the first
    frame :: proc(rig: ^UiRig, items: []string, first: ^SelectState, first_field: tui.Rect, second: ^SelectState, second_field: tui.Rect) {
        UiRigBegin(rig)
        Select(&rig.ui, first_field, items, first)
        Select(&rig.ui, second_field, items, second)
        UiRigEnd(rig)
    }

    UiRigMouse(rig, .PRESS, 4, 1)
    frame(rig, items, &first, first_field, &second, second_field)
    testing.expect(t, first.open)
    testing.expect_value(t, UiRigCell(rig, 2, 3).character, '│')

    // the second opens while the first is open (a program opened it: the first has the events and cannot be asked)
    second.open = true
    frame(rig, items, &first, first_field, &second, second_field)
    frame(rig, items, &first, first_field, &second, second_field)
    testing.expect(t, first.open && second.open)

    // the keys go to the one that opened last, and it is drawn over the other
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .DOWN)
    frame(rig, items, &first, first_field, &second, second_field)
    testing.expect_value(t, second.highlight, 2)
    testing.expect_value(t, first.highlight, 0)
    testing.expect_value(t, UiRigCell(rig, 6, 4).character, '╭')    // the top left corner of the second popup is visible over the first popup

    // Escape closes the top one only; the first is still open and takes the keys now
    UiRigKey(rig, .ESCAPE)
    frame(rig, items, &first, first_field, &second, second_field)
    testing.expect(t, !second.open)
    testing.expect(t, first.open)
    UiRigKey(rig, .DOWN)
    frame(rig, items, &first, first_field, &second, second_field)
    testing.expect_value(t, first.highlight, 1)
    UiRigKey(rig, .ESCAPE)
    frame(rig, items, &first, first_field, &second, second_field)
    testing.expect(t, !first.open)
    testing.expect_value(t, rig.ui.popup_count, 0)
}
