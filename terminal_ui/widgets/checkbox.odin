package widgets

import "core:testing"
import tui ".."

// A checkbox: "[✓] label" (markup). Space or Enter toggle it while it has the focus, a click toggles and focuses it. `checked` is also the
// identity of the widget for focus. Returns true when it was toggled.
Checkbox :: proc(ui: ^Ui, area: tui.Rect, label: string, checked: ^bool) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    changed = CheckboxToggled(ui, area, checked)
    UiAccess(ui, {role = .CHECKBOX, name = label, rect = area, focusable = true, focused = UiFocused(ui, checked), on = checked^})
    mark: string = "[✓]" if checked^ else "[ ]"
    mark_style: tui.Style = ui.theme.check if checked^ else ui.theme.muted
    _, _, hot := UiHover(ui, checked, area)
    CheckboxDraw(ui, area, mark, mark_style, label, UiFocused(ui, checked), hot)
    return
}

// An on/off switch: "━━● label" when on, "●━━ label" when off. The same keys and mouse as the checkbox.
Toggle :: proc(ui: ^Ui, area: tui.Rect, label: string, on: ^bool) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    changed = CheckboxToggled(ui, area, on)
    UiAccess(ui, {role = .TOGGLE, name = label, rect = area, focusable = true, focused = UiFocused(ui, on), on = on^})
    mark: string = "━━●" if on^ else "●━━"
    mark_style: tui.Style = ui.theme.check if on^ else ui.theme.muted
    _, _, hot := UiHover(ui, on, area)
    CheckboxDraw(ui, area, mark, mark_style, label, UiFocused(ui, on), hot)
    return
}

// A group of options (markup), one per row, exactly one chosen: "◉ chosen" and "○ other". While focused, Up Down (k j) Home End move the
// choice; a click on a row chooses it and focuses the group. Returns true when `selected^` changed. `selected` is the identity for focus.
Radio :: proc(ui: ^Ui, area: tui.Rect, options: []string, selected: ^int) -> (changed: bool) {
    if area.width <= 0 || area.height <= 0 || len(options) == 0 {
        return false
    }
    old: int = selected^
    count: int = len(options)

    keys: EventIter
    for key, index in UiNextKey(ui, selected, &keys) {
        used: bool = true
        #partial switch key.code {
        case .UP:
            selected^ -= 1
        case .DOWN:
            selected^ += 1
        case .HOME:
            selected^ = 0
        case .END:
            selected^ = count - 1
        case .CHARACTER:
            switch {
            case key.character == 'k' && key.modifiers == {}:
                selected^ -= 1
            case key.character == 'j' && key.modifiers == {}:
                selected^ += 1
            case:
                used = false
            }
        case:
            used = false
        }
        if used {
            selected^ = clamp(selected^, 0, count - 1)   // at the end Down changes nothing, and Up from there moves back
            UiConsume(ui, index)
        }
    }
    mice: EventIter
    for mouse, index in UiNextMouse(ui, nil, area, &mice) {
        if mouse.kind != .PRESS || mouse.button != .LEFT {
            continue
        }
        ui.focus = selected
        if row := mouse.y - area.y; row < count {
            selected^ = row
        }
        UiConsume(ui, index)
    }
    selected^ = clamp(selected^, 0, count - 1)

    has_focus: bool = UiFocused(ui, selected)
    _, pointer_y, hot := UiHover(ui, selected, area)
    for option, index in options[:min(count, area.height)] {
        row: tui.Rect = {area.x, area.y + index, area.width, 1}
        chosen: bool = index == selected^
        mark: string = "◉" if chosen else "○"
        mark_style: tui.Style = ui.theme.check if chosen else ui.theme.muted
        UiAccess(ui, {role = .RADIO, name = option, rect = row, focusable = chosen, focused = has_focus && chosen, on = chosen, selected = chosen})
        CheckboxDraw(ui, row, mark, mark_style, option, has_focus && chosen, hot && pointer_y == row.y)
    }
    return selected^ != old
}

// Space or Enter (while focused) and left clicks flip `value`.
@(private)
CheckboxToggled :: proc(ui: ^Ui, area: tui.Rect, value: ^bool) -> (changed: bool) {
    keys: EventIter
    for key, index in UiNextKey(ui, value, &keys) {
        if ButtonKeyActivates(key) {
            value^ = !value^
            changed = true
            UiConsume(ui, index)
        }
    }
    mice: EventIter
    for mouse, index in UiNextMouse(ui, nil, area, &mice) {
        if mouse.kind != .PRESS || mouse.button != .LEFT {
            continue
        }
        ui.focus = value
        value^ = !value^
        changed = true
        UiConsume(ui, index)
    }
    return
}

// "mark label" on the first row of `area`; a focused choice is drawn like a selected list row, one under the pointer (`hot`) in theme.hover.
@(private)
CheckboxDraw :: proc(ui: ^Ui, area: tui.Rect, mark: string, mark_style: tui.Style, label: string, has_focus: bool, hot: bool) {
    row: tui.Rect = {area.x, area.y, area.width, 1}
    base, mark_drawn: tui.Style = ui.theme.text, mark_style
    switch {
    case has_focus:
        tui.TuiFill(ui.t, row, ' ', ui.theme.selected)
        base, mark_drawn = ui.theme.selected, ui.theme.selected
    case hot:
        tui.TuiFill(ui.t, row, ' ', ui.theme.hover)
        base = StylePatch(base, ui.theme.hover)
    }
    pen: Pen = PenBegin(ui.t, row, ui.glyphs[:], .ELLIPSIS, base = base)
    PenWrite(&pen, mark, mark_drawn)
    PenWrite(&pen, " ")
    PenMarkup(&pen, label)
    PenFinish(&pen)
}

@(test)
CheckboxTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 24, 6)
    defer UiRigDestroy(rig)
    checked: bool
    on: bool
    selected: int

    UiRigBegin(rig)
    Checkbox(&rig.ui, {0, 0, 20, 1}, "[b]Save[/]", &checked)
    Toggle(&rig.ui, {0, 1, 20, 1}, "Dark", &on)
    Radio(&rig.ui, {0, 2, 20, 3}, {"one", "two", "three"}, &selected)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "[ ] Save")
    testing.expect_value(t, UiRigRow(rig, 1), "●━━ Dark")
    testing.expect_value(t, UiRigRow(rig, 2), "◉ one")
    testing.expect_value(t, UiRigRow(rig, 3), "○ two")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.muted.fg)
    testing.expect(t, .BOLD in UiRigCell(rig, 4, 0).style.attrs)
    testing.expect_value(t, UiRigCell(rig, 0, 2).style.fg, rig.ui.theme.check.fg)

    // a click toggles and focuses; the checked mark uses the check style
    UiRigMouse(rig, .PRESS, 3, 0)
    UiRigMouse(rig, .PRESS, 10, 1)
    UiRigBegin(rig)
    testing.expect(t, Checkbox(&rig.ui, {0, 0, 20, 1}, "Save", &checked))
    testing.expect(t, Toggle(&rig.ui, {0, 1, 20, 1}, "Dark", &on))
    UiRigEnd(rig)
    testing.expect(t, checked && on)
    UiRigBegin(rig)
    Checkbox(&rig.ui, {0, 0, 20, 1}, "Save", &checked)
    Toggle(&rig.ui, {0, 1, 20, 1}, "Dark", &on)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "━━● Dark")
    testing.expect_value(t, UiRigCell(rig, 1, 0).style.fg, rig.ui.theme.check.fg)   // the checkbox: [✓]
    testing.expect_value(t, UiRigRow(rig, 0), "[✓] Save")
    testing.expect(t, UiFocused(&rig.ui, &on))

    // the focused one is drawn as a selected row and Space flips it back; other keys are left alone
    UiRigKey(rig, .CHARACTER, ' ')
    UiRigKey(rig, .CHARACTER, 'x')
    UiRigBegin(rig)
    testing.expect(t, Toggle(&rig.ui, {0, 1, 20, 1}, "Dark", &on))
    UiRigEnd(rig)
    testing.expect(t, !on)
    it: EventIter
    rest, more := UiUnhandled(&rig.ui, &it)
    testing.expect(t, more && rest.(tui.Key).character == 'x')
    UiRigBegin(rig)
    Toggle(&rig.ui, {0, 1, 20, 1}, "Dark", &on)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 10, 1).style.bg, rig.ui.theme.selected.bg)   // the whole row is filled

    // radio: Down, j, End and Home move and stop at the ends; a click chooses
    UiFocus(&rig.ui, &selected)
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .CHARACTER, 'j')
    UiRigKey(rig, .DOWN)
    UiRigBegin(rig)
    testing.expect(t, Radio(&rig.ui, {0, 2, 20, 3}, {"one", "two", "three"}, &selected))
    UiRigEnd(rig)
    testing.expect_value(t, selected, 2)
    UiRigKey(rig, .HOME)
    UiRigBegin(rig)
    Radio(&rig.ui, {0, 2, 20, 3}, {"one", "two", "three"}, &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 0)
    UiRigKey(rig, .UP)
    UiRigBegin(rig)
    testing.expect(t, !Radio(&rig.ui, {0, 2, 20, 3}, {"one", "two", "three"}, &selected))
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 0, 2).style.bg, rig.ui.theme.selected.bg)
    UiRigMouse(rig, .PRESS, 2, 4)
    UiRigBegin(rig)
    Radio(&rig.ui, {0, 2, 20, 3}, {"one", "two", "three"}, &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 2)
    testing.expect_value(t, UiRigRow(rig, 4), "◉ three")

    // an out of range selection is pulled back; a label wider than the area is cut; fewer rows than options; nothing to show
    selected = 9
    UiRigBegin(rig)
    Radio(&rig.ui, {0, 0, 4, 2}, {"alpha", "beta", "gamma"}, &selected)
    UiRigEnd(rig)
    testing.expect_value(t, selected, 2)
    testing.expect_value(t, UiRigRow(rig, 0), "○ a…")
    testing.expect_value(t, UiRigRow(rig, 1), "○ b…")
    UiRigBegin(rig)
    testing.expect(t, !Radio(&rig.ui, {0, 0, 4, 2}, {}, &selected))
    testing.expect(t, !Radio(&rig.ui, {0, 0, 0, 2}, {"a"}, &selected))
    testing.expect(t, !Checkbox(&rig.ui, {0, 0, 4, 0}, "a", &checked))
    UiRigEnd(rig)
}

@(test)
CheckboxScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        checked, on: bool,
        selected: int,
        changed: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 6)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        program.changed += int(Checkbox(ui, {0, 0, 20, 1}, "Save", &program.checked))
        program.changed += int(Toggle(ui, {0, 1, 20, 1}, "Dark", &program.on))
        program.changed += int(Radio(ui, {0, 2, 20, 3}, {"one", "two", "three"}, &program.selected))
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .CHECKBOX, "Save")
            return ok && !node.on && node.focusable && node.rect == tui.Rect{0, 0, 20, 1}
        }, "the checkbox lists itself, off"),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .TOGGLE, "Dark") && ThingShown(c, .RADIO, "three") }, "toggle and radio choices are listed"),
        ClickOn(.CHECKBOX, "Save"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .CHECKBOX, "Save")
            return (cast(^Program)c.data).checked && node.on && IsFocused(c, .CHECKBOX, "Save") && RowHas(c, 0, "[✓] Save")
        }, "the click checked it and focused it"),
        Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return !(cast(^Program)c.data).checked }, "Enter flips it back"),
        ClickOn(.TOGGLE, "Dark"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .TOGGLE, "Dark")
            return node.on && RowHas(c, 1, "━━● Dark")
        }, "the toggle is on"),
        ClickOn(.RADIO, "two"),
        Key(.DOWN),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            two, _ := UiAccessFind(c.ui, .RADIO, "two")
            three, _ := UiAccessFind(c.ui, .RADIO, "three")
            return (cast(^Program)c.data).selected == 2 && three.on && !two.on && IsFocused(c, .RADIO, "three")
        }, "the click chose two, Down moved to three"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
    testing.expect_value(t, program.changed, 5)
}
