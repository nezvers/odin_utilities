package widgets

import "core:testing"
import tui ".."

ButtonState :: struct {
    pressed: bool,                                       // pressed this frame (the same as the result)
}

// A push button: `label` (markup) centered in `area`, which it fills. Enter or Space press it while it has the focus. With the mouse it presses
// on release, and only if the pointer is still over it, so a click can be cancelled by dragging away; while held it is drawn pressed.
// `left`: the label starts at the left of the top row instead, wrapped over the rows of `area` (a list of answers).
// Returns true on the frame it was pressed.
Button :: proc(ui: ^Ui, area: tui.Rect, label: string, state: ^ButtonState, left: bool = false) -> (pressed: bool) {
    state.pressed = false
    if area.width <= 0 || area.height <= 0 {
        return false
    }
    UiAccess(ui, {role = .BUTTON, name = label, rect = area, focusable = true, focused = UiFocused(ui, state)})

    keys: EventIter
    for key, index in UiNextKey(ui, state, &keys) {
        if ButtonKeyActivates(key) {
            state.pressed = true
            UiConsume(ui, index)
        }
    }

    mice: EventIter
    for mouse, index in UiNextMouse(ui, state, area, &mice) {
        inside: bool = tui.TuiRectContains(tui.TuiRectIntersect(area, tui.TuiClipRect(ui.t)), mouse.x, mouse.y)
        #partial switch mouse.kind {
        case .PRESS:
            if mouse.button != .LEFT || !inside {
                continue
            }
            ui.focus = state
            ui.active = state
        case .DRAG:
            if ui.active != state {
                continue
            }
        case .RELEASE:
            if ui.active != state {
                continue
            }
            ui.active = nil
            state.pressed ||= inside
        case:
            continue
        }
        UiConsume(ui, index)
    }

    _, _, hot := UiHover(ui, state, area)
    style: tui.Style = ui.theme.button
    switch {
    case ui.active == state:
        style = ui.theme.button_pressed
    case UiFocused(ui, state):
        style = ui.theme.button_focused
    case hot:
        style = StylePatch(style, ui.theme.hover)
    }
    tui.TuiFill(ui.t, area, ' ', style)
    if left {
        wrapped: Pen = PenBegin(ui.t, area, ui.glyphs[:], .WORD, .LEFT, style)
        PenMarkup(&wrapped, label)
        PenFinish(&wrapped)
        return state.pressed
    }
    width: int = MarkupWidth(ui.glyphs[:], label)
    row: tui.Rect = {area.x, area.y + (area.height - 1) / 2, area.width, 1}
    pen: Pen = PenBegin(ui.t, row, ui.glyphs[:], .ELLIPSIS, .CENTER if width <= area.width else .LEFT, style)
    PenMarkup(&pen, label)
    PenFinish(&pen)
    return state.pressed
}

// Enter, or Space without a modifier: what presses a button, flips a checkbox.
@(private)
ButtonKeyActivates :: proc(key: tui.Key) -> bool {
    return key.code == .ENTER || (key.code == .CHARACTER && key.character == ' ' && key.modifiers == {})
}

@(test)
ButtonTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 5)
    defer UiRigDestroy(rig)
    state: ButtonState

    // drawn centered on the middle row, the whole area has the button style
    UiRigBegin(rig)
    pressed: bool = Button(&rig.ui, {2, 1, 10, 3}, "[b]Ok[/]", &state)
    UiRigEnd(rig)
    testing.expect(t, !pressed)
    testing.expect_value(t, UiRigRow(rig, 2), "      Ok")
    testing.expect_value(t, UiRigCell(rig, 2, 1).style.bg, rig.ui.theme.button.bg)
    testing.expect_value(t, UiRigCell(rig, 11, 3).style.bg, rig.ui.theme.button.bg)
    testing.expect(t, .BOLD in UiRigCell(rig, 6, 2).style.attrs)

    // Enter does nothing without the focus, with it the button is pressed and drawn focused
    UiRigKey(rig, .ENTER)
    UiRigBegin(rig)
    testing.expect(t, !Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .ENTER)
    UiRigBegin(rig)
    testing.expect(t, Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 2, 1).style.bg, rig.ui.theme.button_focused.bg)
    UiRigKey(rig, .CHARACTER, ' ')
    UiRigBegin(rig)
    testing.expect(t, Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)
    UiRigKey(rig, .CHARACTER, ' ', {.CTRL})
    UiRigBegin(rig)
    testing.expect(t, !Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)

    // a click presses on release, drawn pressed while held
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .PRESS, 4, 2)
    UiRigBegin(rig)
    testing.expect(t, !Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)
    testing.expect(t, UiFocused(&rig.ui, &state))
    testing.expect_value(t, UiRigCell(rig, 2, 1).style.bg, rig.ui.theme.button_pressed.bg)
    UiRigMouse(rig, .RELEASE, 4, 2)
    UiRigBegin(rig)
    testing.expect(t, Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)
    testing.expect(t, rig.ui.active == nil)

    // dragging away cancels it
    UiRigMouse(rig, .PRESS, 4, 2)
    UiRigMouse(rig, .DRAG, 15, 4)
    UiRigMouse(rig, .RELEASE, 15, 4)
    UiRigBegin(rig)
    testing.expect(t, !Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)

    // a press outside does nothing; a right button neither
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .PRESS, 15, 2)
    UiRigMouse(rig, .PRESS, 4, 2, .RIGHT)
    UiRigBegin(rig)
    testing.expect(t, !Button(&rig.ui, {2, 1, 10, 3}, "Ok", &state))
    UiRigEnd(rig)
    testing.expect(t, !UiFocused(&rig.ui, &state) && rig.ui.active == nil)

    // a label wider than the button is cut with an ellipsis and starts at the left
    UiRigBegin(rig)
    Button(&rig.ui, {0, 4, 6, 1}, "a long label", &state)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 4), "a lon…")

    // a wide character label, and zero size areas
    UiRigBegin(rig)
    Button(&rig.ui, {0, 0, 6, 1}, "世界", &state)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " 世界")
    UiRigBegin(rig)
    testing.expect(t, !Button(&rig.ui, {0, 0, 0, 1}, "x", &state))
    testing.expect(t, !Button(&rig.ui, {0, 0, 3, 0}, "x", &state))
    UiRigEnd(rig)
}

@(test)
ButtonScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        ok, cancel: ButtonState,
        ok_count, cancel_count: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 4)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        program.ok_count += int(Button(ui, {0, 0, 8, 1}, "OK", &program.ok))
        program.cancel_count += int(Button(ui, {10, 0, 10, 1}, "Cancel", &program.cancel))
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .BUTTON, "Cancel")
            return ok && node.rect == tui.Rect{10, 0, 10, 1} && node.focusable && !node.focused
        }, "both buttons are listed with their areas"),
        ClickOn(.BUTTON, "Cancel"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.cancel_count == 1 && program.ok_count == 0 && IsFocused(c, .BUTTON, "Cancel")
        }, "the click pressed Cancel and focused it"),
        Key(.ENTER),
        KeyChar(' '),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return (cast(^Program)c.data).cancel_count == 3 }, "Enter and Space press the focused button"),
        ClickOn(.BUTTON, "OK"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            return program.ok_count == 1 && IsFocused(c, .BUTTON, "OK") && RowHas(c, 0, "OK")
        }, "the focus moved to OK"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
ButtonLeftTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 12, 4)
    defer UiRigDestroy(rig)
    state: ButtonState
    UiRigBegin(rig)
    Button(&rig.ui, {0, 0, 12, 3}, "1) Yes, run it now", &state, left = true)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "1) Yes, run")
    testing.expect_value(t, UiRigRow(rig, 1), "it now")
    testing.expect_value(t, UiRigCell(rig, 11, 2).style.bg, rig.ui.theme.button.bg)
}
