package widgets

import "core:testing"
import "core:time"
import tui ".."

// A dialog over the rest of the frame. What was drawn before it is dimmed, `area` is cleared and gets a focused box with a title (markup).
//
//   if confirm {
//       inner: tui.Rect = Modal(&ui, tui.Rect{20, 5, 40, 7}, &confirm, "[b]Delete?[/]")
//       ... widgets inside `inner` ...
//   }

// What the fade of the modal needs between frames; `UiBegin` clears it on a frame without a modal, so the next one fades in again.
ModalFade :: struct {
    tween: UiTweenState,
    active: bool,
}

// `open` is the program's flag for showing it. While it is true the widgets drawn before the modal get no keys or mouse events (from the frame
// after it opened: it is drawn last, so `UiBegin` of the first frame does not know yet). Esc, or a press outside `area`, set it to false, and so
// does the program (a Cancel button inside). Draw the modal last, then the widgets that go inside it: they get the events.
//
// With `fade` the background darkens over that time instead of at once (truecolor only: other colors are dimmed right away). It needs frames:
// wait with `UiTimeout`.
Modal :: proc(ui: ^Ui, area: tui.Rect, open: ^bool, title: string = "", fade: time.Duration = 0) -> tui.Rect {
    ModalBegin(ui, open)
    return ModalDraw(ui, area, open, title, fade)
}

// The first half of a modal: takes the events of the frame back from under it. A widget that needs its keys to size itself (a palette) handles
// them between this and `ModalDraw`.
ModalBegin :: proc(ui: ^Ui, open: ^bool) {
    assert(open != nil)
    ui.modal_open = open
    if ui.held != nil {
        ui.events = ui.held
        ui.handled = ui.handled_store[:len(ui.held)]
        ui.held = nil
    }
    if ui.pointer_held == .MODAL {
        ui.pointer_held = .NO
    }
    tui.TuiCursor(ui.t, 0, 0, false)                     // a caret of a field under the dialog
}

// The second half: Esc and presses outside `area` close it, then it is drawn.
ModalDraw :: proc(ui: ^Ui, area: tui.Rect, open: ^bool, title: string = "", fade: time.Duration = 0) -> tui.Rect {
    for event, index in ui.events {
        if ui.handled[index] {
            continue
        }
        #partial switch value in event {
        case tui.Key:
            if value.code == .ESCAPE {
                open^ = false
                ui.handled[index] = true
            }
        case tui.Mouse:
            if tui.TuiRectContains(area, value.x, value.y) {
                continue
            }
            if value.kind == .PRESS {
                open^ = false
            }
            ui.handled[index] = true                     // nothing outside the dialog reacts
        }
    }
    if !ui.modal_fade.active {
        ui.modal_fade = {active = true}
        UiTweenSet(&ui.modal_fade.tween, 0)
    }
    ModalDim(ui.t, UiTween(ui, &ui.modal_fade.tween, 1, fade))
    UiAccess(ui, {role = .DIALOG, name = title, rect = area, open = open^})
    return Box(ui, area, title, {focused = true, fill = ui.theme.modal})
}

// Darkens the whole screen: truecolor goes `amount` (0 to 1) of the way to a third of its value. Other foregrounds get DIM and other backgrounds,
// which cannot be dimmed, are dropped.
@(private)
ModalDim :: proc(t: ^tui.Tui, amount: f64) {
    for &cell in t.back {
        if cell.style.fg.kind == .RGB {
            cell.style.fg = ModalScale(cell.style.fg, amount)
        } else {
            cell.style.attrs += {.DIM}
        }
        if cell.style.bg.kind == .RGB {
            cell.style.bg = ModalScale(cell.style.bg, amount)
        } else {
            cell.style.bg = {}
        }
    }
}

@(private)
ModalScale :: proc(color: tui.Color, amount: f64) -> tui.Color {
    factor: f64 = 1 - clamp(amount, 0, 1) * 2 / 3
    return tui.TuiColorRgb(u8(f64(color.r) * factor), u8(f64(color.g) * factor), u8(f64(color.b) * factor))
}

@(test)
ModalTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 8)
    defer UiRigDestroy(rig)
    rig.ui.now = time.tick_now()

    open: bool = true
    below: int                                           // a widget under the modal: its identity
    area: tui.Rect = {5, 2, 20, 4}

    // frame 1: the modal is drawn last, so the widget under it still gets events (nothing knew it was open)
    UiRigBegin(rig)
    tui.TuiText(&rig.screen, 0, 0, "under", {fg = tui.TuiColorRgb(200, 100, 50)})
    inner: tui.Rect = Modal(&rig.ui, area, &open, "Sure?")
    UiRigEnd(rig)
    testing.expect_value(t, inner, tui.Rect{6, 3, 18, 2})
    testing.expect_value(t, UiRigRow(rig, 2), "     ╭ Sure? ───────────╮")
    testing.expect_value(t, UiRigRow(rig, 0), "under")
    // dimmed to a third at once without a fade, and the dialog itself is not
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, tui.TuiColorRgb(66, 33, 16))

    // frame 2: keys and the mouse are held back from what is drawn first and given to the content
    UiRigKey(rig, .CHARACTER, 'x')
    UiRigMouse(rig, .MOVE, 1, 1)
    UiRigBegin(rig)
    testing.expect_value(t, len(rig.ui.events), 0)       // the widgets under the modal see nothing
    testing.expect(t, !UiPointerOn(&rig.ui, &below, {0, 0, 30, 8}))
    _, _, hovered := UiHover(&rig.ui, &below, {0, 0, 30, 8})
    testing.expect(t, !hovered)
    _ = Modal(&rig.ui, area, &open, "Sure?")
    testing.expect_value(t, len(rig.ui.events), 2)       // the content gets them
    testing.expect(t, open)
    key, is_key := rig.ui.events[0].(tui.Key)
    testing.expect(t, is_key && key.character == 'x')
    testing.expect(t, UiPointerOn(&rig.ui, &below, {0, 0, 30, 8}))   // the pointer is free for the content again
    UiRigEnd(rig)

    // a press outside closes it and goes no further; one inside does not close
    UiRigMouse(rig, .PRESS, 10, 3)
    UiRigBegin(rig)
    _ = Modal(&rig.ui, area, &open, "Sure?")
    testing.expect(t, open)
    UiRigEnd(rig)
    UiRigMouse(rig, .PRESS, 0, 7)
    UiRigBegin(rig)
    _ = Modal(&rig.ui, area, &open, "Sure?")
    testing.expect(t, !open)
    unhandled: EventIter
    _, any_left := UiUnhandled(&rig.ui, &unhandled)
    testing.expect(t, !any_left)                         // the press was used by the modal
    UiRigEnd(rig)

    // closed: events reach the widgets again
    UiRigKey(rig, .CHARACTER, 'y')
    UiRigBegin(rig)
    testing.expect_value(t, len(rig.ui.events), 1)
    UiRigEnd(rig)

    // Esc closes and is consumed
    open = true
    UiRigBegin(rig)
    _ = Modal(&rig.ui, area, &open, "Sure?")
    UiRigEnd(rig)
    UiRigKey(rig, .ESCAPE)
    UiRigBegin(rig)
    _ = Modal(&rig.ui, area, &open, "Sure?")
    testing.expect(t, !open)
    again: EventIter
    _, left := UiUnhandled(&rig.ui, &again)
    testing.expect(t, !left)
    UiRigEnd(rig)
}

@(test)
ModalFadeTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 6)
    defer UiRigDestroy(rig)
    rig.ui.now = time.tick_now()
    open: bool = true
    area: tui.Rect = {4, 2, 10, 3}
    fade: time.Duration = 200 * time.Millisecond

    // the fade starts at the full color and darkens with the frames
    UiRigBegin(rig)
    tui.TuiText(&rig.screen, 0, 0, "x", {fg = tui.TuiColorRgb(150, 150, 150)})
    _ = Modal(&rig.ui, area, &open, "", fade)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg.r, 150)
    testing.expect(t, rig.ui.animating)

    rig.ui.now = time.tick_add(rig.ui.now, 100 * time.Millisecond)
    UiRigBegin(rig)
    tui.TuiText(&rig.screen, 0, 0, "x", {fg = tui.TuiColorRgb(150, 150, 150)})
    _ = Modal(&rig.ui, area, &open, "", fade)
    UiRigEnd(rig)
    middle: u8 = UiRigCell(rig, 0, 0).style.fg.r
    testing.expect(t, middle < 150 && middle > 50)

    rig.ui.now = time.tick_add(rig.ui.now, 300 * time.Millisecond)
    UiRigBegin(rig)
    tui.TuiText(&rig.screen, 0, 0, "x", {fg = tui.TuiColorRgb(150, 150, 150)})
    _ = Modal(&rig.ui, area, &open, "", fade)
    UiRigEnd(rig)
    settled: u8 = UiRigCell(rig, 0, 0).style.fg.r
    testing.expect(t, settled >= 49 && settled <= 50)
    testing.expect(t, !rig.ui.animating)

    // indexed colors are dimmed with the attribute and their background is dropped
    UiRigBegin(rig)
    tui.TuiText(&rig.screen, 0, 0, "x", {fg = tui.COLOR_RED, bg = tui.COLOR_BLUE})
    _ = Modal(&rig.ui, area, &open, "", fade)
    UiRigEnd(rig)
    cell: tui.Cell = UiRigCell(rig, 0, 0)
    testing.expect(t, .DIM in cell.style.attrs && cell.style.bg.kind == .DEFAULT)

    // a frame without a modal resets the fade
    UiRigBegin(rig)
    UiRigEnd(rig)
    UiRigBegin(rig)
    testing.expect(t, !rig.ui.modal_fade.active)
    UiRigEnd(rig)
}

@(test)
ModalScriptTest :: proc(t: ^testing.T) {
    open: bool = true
    draw :: proc(ui: ^Ui, data: rawptr) {
        open: ^bool = cast(^bool)data
        if open^ {
            Modal(ui, {5, 2, 20, 4}, open, "Sure?")
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 8)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { node, ok := UiAccessFind(c.ui, .DIALOG, "Sure?"); return ok && node.open }, "the dialog lists itself, open"),
        Expect(proc(c: ^ScriptContext) -> bool { return TextShown(c, 0, "Sure?") }, "its title is drawn"),
        Key(.ESCAPE),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return !ThingShown(c, .DIALOG, "") && !(cast(^bool)c.data)^ }, "Esc closed it"),
    }
    report: Report = ScriptRun(rig, script, draw, &open)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
