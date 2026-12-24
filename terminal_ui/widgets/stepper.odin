package widgets

import "core:fmt"
import "core:testing"
import tui ".."

StepperState :: struct {
    current: int,                                        // the step being done; as many as there are steps when all are
    blocked: bool,                                       // the current step was not valid when it was to be left
}

StepperOptions :: struct {
    // What is wrong with a step, "" if nothing: asked when a step is left forward, and while the stepper is blocked, to show the message as it
    // is now. The string must stay valid until the end of the frame.
    validate: proc(step: int, data: rawptr) -> string,
    data: rawptr,                                        // for validate
}

STEPPER_GAP :: 4                                         // " ── " between two steps

// The steps of a wizard in a row, "✓ Account ── ● Profile ── ○ Confirm": done, current and still to do. Titles are markup. When they do not
// fit, only the current one is shown, as "● 2/3 Profile".
//
// While focused, Left and Right go back and on and Home to the first step; so does a click on a step. Going on asks `options.validate` about
// every step that is left; the first that is not valid becomes the current one, marked ✗, with its message on the second row of `area` if
// there is one. Next and Back buttons call `StepperNext` and `StepperBack`. Call it after the fields of the step, so the message is about what
// they hold this frame. Returns true when `state.current` changed; with every step done it is len(steps).
Stepper :: proc(ui: ^Ui, area: tui.Rect, steps: []string, state: ^StepperState, options: StepperOptions = {}) -> (changed: bool) {
    count: int = len(steps)
    if area.width <= 0 || area.height <= 0 || count == 0 {
        return false
    }
    old: int = state.current
    state.current = clamp(state.current, 0, count)
    row: tui.Rect = {area.x, area.y, area.width, 1}

    total: int = StepperStart(ui, steps, count, row.x) - STEPPER_GAP - row.x
    compact: bool = total > row.width

    keys: EventIter
    for key, index in UiNextKey(ui, state, &keys) {
        if key.modifiers != {} {
            continue
        }
        #partial switch key.code {
        case .LEFT:
            StepperBack(state)
        case .RIGHT:
            StepperNext(state, count, options)
        case .HOME:
            StepperGo(state, 0, count, options)
        case:
            continue
        }
        UiConsume(ui, index)
    }
    mice: EventIter
    for mouse, index in UiNextMouse(ui, nil, row, &mice) {
        if mouse.kind != .PRESS || mouse.button != .LEFT {
            continue
        }
        ui.focus = state
        if !compact {
            for step in 0 ..< count {
                if tui.TuiRectContains(StepperRect(ui, steps, step, row), mouse.x, mouse.y) {
                    StepperGo(state, step, count, options)
                    break
                }
            }
        }
        UiConsume(ui, index)
    }

    // The message as of now; once there is none the stepper is no longer blocked.
    message: string
    if state.blocked {
        if options.validate != nil && state.current < count {
            message = options.validate(state.current, options.data)
        }
        state.blocked = message != ""
    }

    pointer_x, pointer_y, hot := UiHover(ui, state, row)
    if compact {
        step: int = min(state.current, count - 1)
        counter: [24]byte
        StepperList(ui, row, steps[step], step, state)
        StepperDraw(ui, row, steps[step], fmt.bprintf(counter[:], "%d/%d ", step + 1, count), step, state, false)
    } else {
        for title, step in steps {
            rect: tui.Rect = StepperRect(ui, steps, step, row)
            StepperList(ui, rect, title, step, state)
            StepperDraw(ui, rect, title, "", step, state, hot && tui.TuiRectContains(rect, pointer_x, pointer_y))
            if step < count - 1 {
                style: tui.Style = ui.theme.success if step < state.current else ui.theme.muted
                tui.TuiText(ui.t, rect.x + rect.width + 1, row.y, "──", style)
            }
        }
    }
    if message != "" && area.height > 1 {
        TextDraw(ui.t, area.x, area.y + 1, message, ui.theme.error, area.width)
        UiAccess(ui, {role = .STATUS, name = message, text = message, rect = {area.x, area.y + 1, area.width, 1}})
    }
    return state.current != old
}

// A step is a TAB: `selected` is the current one, `on` one that is done; the Tab key stops at the current one.
@(private)
StepperList :: proc(ui: ^Ui, rect: tui.Rect, title: string, step: int, state: ^StepperState) {
    current: bool = step == state.current
    UiAccess(ui, {role = .TAB, name = title, rect = rect, focusable = current, focused = current && UiFocused(ui, state), on = step < state.current, selected = current})
}

// Goes on from the current step if it is valid, past the last one when it is the last. Returns false, and blocks, if it is not.
StepperNext :: proc(state: ^StepperState, count: int, options: StepperOptions = {}) -> (moved: bool) {
    if state.current >= count {
        return false
    }
    if options.validate != nil && options.validate(state.current, options.data) != "" {
        state.blocked = true
        return false
    }
    state.current += 1
    state.blocked = false
    return true
}

// Goes back one step, whatever the state of the current one.
StepperBack :: proc(state: ^StepperState) -> (moved: bool) {
    if state.current <= 0 {
        return false
    }
    state.current -= 1
    state.blocked = false
    return true
}

// Goes to `step`: straight back, or on as far as the steps are valid.
StepperGo :: proc(state: ^StepperState, step: int, count: int, options: StepperOptions = {}) -> (there: bool) {
    if step < state.current {
        state.current = max(step, 0)
        state.blocked = false
    }
    for state.current < min(step, count) {
        StepperNext(state, count, options) or_return
    }
    return true
}

// Where step `step` would start when the first one starts at `x`: "mark title" and the gap, summed over the steps before it (a row of steps
// is short, and this needs no array).
@(private)
StepperStart :: proc(ui: ^Ui, steps: []string, step: int, x: int) -> int {
    result: int = x
    for title in steps[:step] {
        result += 2 + MarkupWidth(ui.glyphs[:], title) + STEPPER_GAP
    }
    return result
}

@(private)
StepperRect :: proc(ui: ^Ui, steps: []string, step: int, row: tui.Rect) -> tui.Rect {
    return {StepperStart(ui, steps, step, row.x), row.y, 2 + MarkupWidth(ui.glyphs[:], steps[step]), 1}
}

// One step: its mark, a space, `prefix` (the "2/3 " of the compact form) and the title.
@(private)
StepperDraw :: proc(ui: ^Ui, area: tui.Rect, title: string, prefix: string, step: int, state: ^StepperState, lit: bool) {
    mark: string = "○"
    mark_style, style: tui.Style = ui.theme.muted, ui.theme.muted
    switch {
    case step < state.current:
        mark, mark_style, style = "✓", ui.theme.success, ui.theme.text
    case step == state.current:
        mark, mark_style, style = "●", ui.theme.accent, ui.theme.title
        if state.blocked {
            mark, mark_style = "✗", ui.theme.error
        }
        if UiFocused(ui, state) {
            style = StylePatch(style, ui.theme.accent)
        }
    }
    if lit {
        style = StylePatch(style, ui.theme.hover)
    }
    pen: Pen = PenBegin(ui.t, area, ui.glyphs[:], .ELLIPSIS)
    PenWrite(&pen, mark, mark_style)
    PenWrite(&pen, " ")
    PenWrite(&pen, prefix, style)
    PenMarkup(&pen, title, style)
    PenFinish(&pen)
}

@(private = "file")
StepperTestValidate :: proc(step: int, data: rawptr) -> string {
    filled: ^[3]bool = cast(^[3]bool)data
    if step < 3 && !filled[step] {
        return "this step is empty"
    }
    return ""
}

@(test)
StepperTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 4)
    defer UiRigDestroy(rig)
    state: StepperState
    steps: [3]string = {"Account", "Profile", "Confirm"}
    filled: [3]bool

    // the steps in a row: nothing done yet, the first current
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "● Account ── ○ Profile ── ○ Confirm")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.accent.fg)
    testing.expect_value(t, UiRigCell(rig, 13, 0).style.fg, rig.ui.theme.muted.fg)

    // going on is free without a validator; the done step is a check mark in the success color, the line behind it too
    testing.expect(t, StepperNext(&state, 3))
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "✓ Account ── ● Profile ── ○ Confirm")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.success.fg)
    testing.expect_value(t, UiRigCell(rig, 10, 0).style.fg, rig.ui.theme.success.fg)

    // a validator blocks: the step stays, is marked and its message is shown on the second row; fixing it unblocks the mark
    options: StepperOptions = {validate = StepperTestValidate, data = &filled}
    state = {}
    testing.expect(t, !StepperNext(&state, 3, options))
    testing.expect(t, state.blocked && state.current == 0)
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "✗ Account ── ○ Profile ── ○ Confirm")
    testing.expect_value(t, UiRigRow(rig, 1), "this step is empty")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.error.fg)
    filled[0] = true
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "● Account ── ○ Profile ── ○ Confirm")
    testing.expect_value(t, UiRigRow(rig, 1), "")

    // Right with the focus goes on as far as valid; going to a later step stops at the first invalid one; going back is free
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .RIGHT)
    UiRigBegin(rig)
    testing.expect(t, Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options))
    UiRigEnd(rig)
    testing.expect_value(t, state.current, 1)
    UiRigKey(rig, .RIGHT)
    UiRigBegin(rig)
    testing.expect(t, !Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options))
    UiRigEnd(rig)
    testing.expect(t, state.blocked)
    UiRigKey(rig, .LEFT)
    UiRigBegin(rig)
    testing.expect(t, Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options))
    UiRigEnd(rig)
    testing.expect(t, state.current == 0 && !state.blocked)
    testing.expect(t, !StepperGo(&state, 2, 3, options))
    testing.expect_value(t, state.current, 1)
    UiRigKey(rig, .HOME)
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, state.current, 0)
    UiRigKey(rig, .LEFT)
    UiRigBegin(rig)
    testing.expect(t, !Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options))
    UiRigEnd(rig)

    // a click on a step goes there (on only while valid), the gap between steps does nothing
    filled = {true, true, true}
    UiRigMouse(rig, .PRESS, 28, 0)
    UiRigBegin(rig)
    testing.expect(t, Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options))
    UiRigEnd(rig)
    testing.expect_value(t, state.current, 2)
    UiRigMouse(rig, .PRESS, 9, 0)
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, state.current, 2)

    // all steps done: the current index is past the last one and every mark is a check
    testing.expect(t, StepperNext(&state, 3, options))
    testing.expect(t, !StepperNext(&state, 3, options))
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 0, 40, 2}, steps[:], &state, options)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "✓ Account ── ✓ Profile ── ✓ Confirm")

    // too narrow for all: only the current step with its number; a wide title is cut
    state = {current = 1}
    UiRigBegin(rig)
    Stepper(&rig.ui, {0, 2, 20, 1}, steps[:], &state)
    Stepper(&rig.ui, {0, 3, 8, 1}, steps[:], &state)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 2), "● 2/3 Profile")
    testing.expect_value(t, UiRigRow(rig, 3), "● 2/3 P…")

    // no steps and no room
    UiRigBegin(rig)
    testing.expect(t, !Stepper(&rig.ui, {0, 0, 20, 1}, {}, &state))
    testing.expect(t, !Stepper(&rig.ui, {0, 0, 0, 1}, steps[:], &state))
    UiRigEnd(rig)
}

@(test)
StepperScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        stepper: StepperState,
        filled: bool,
        steps: [3]string,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.steps = {"Account", "Profile", "Confirm"}
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 5)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        validate :: proc(step: int, data: rawptr) -> string {
            program: ^Program = cast(^Program)data
            if step == 0 && !program.filled {
                return "account is empty"
            }
            return ""
        }
        Checkbox(ui, {0, 3, 20, 1}, "Filled", &program.filled)
        Stepper(ui, {0, 0, 40, 2}, program.steps[:], &program.stepper, {validate = validate, data = program})
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            account, _ := UiAccessFind(c.ui, .TAB, "Account")
            profile, _ := UiAccessFind(c.ui, .TAB, "Profile")
            return account.selected && !account.on && !profile.selected && account.rect == tui.Rect{0, 0, 9, 1} && profile.rect.x == 13
        }, "the steps are listed as tabs, the first is current"),
        ClickOn(.TAB, "Profile"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            account, _ := UiAccessFind(c.ui, .TAB, "Account")
            message, ok := UiAccessFind(c.ui, .STATUS, "account is empty")
            return (cast(^Program)c.data).stepper.current == 0 && account.selected && ok && message.rect.y == 1 && RowHas(c, 1, "account is empty")
        }, "an invalid step blocks going on and says why"),
        ClickOn(.CHECKBOX, "Filled"),
        ClickOn(.TAB, "Profile"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            account, _ := UiAccessFind(c.ui, .TAB, "Account")
            profile, _ := UiAccessFind(c.ui, .TAB, "Profile")
            _, message := UiAccessFind(c.ui, .STATUS, "account is empty")
            return account.on && !account.selected && profile.selected && profile.focused && !message
        }, "once valid the click goes on and the first step is done"),
        Key(.LEFT),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            account, _ := UiAccessFind(c.ui, .TAB, "Account")
            return account.selected && !account.on
        }, "Left goes back"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
