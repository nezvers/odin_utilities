package widgets

import "core:testing"
import "core:time"
import tui ".."

SpinnerKind :: enum u8 {
    DOTS,                                                // ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏
    LINE,                                                // - \ | /
    ARC,                                                 // ◜ ◠ ◝ ◞ ◡ ◟
}

SpinnerOptions :: struct {
    kind: SpinnerKind,
    interval: time.Duration,                             // time per frame; 0: the speed of the kind
    style: tui.Style,                                    // patched over theme.accent: the spinning symbol
}

@(rodata)
SPINNER_FRAMES := [SpinnerKind][]rune {
    .DOTS = {'⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'},
    .LINE = {'-', '\\', '|', '/'},
    .ARC = {'◜', '◠', '◝', '◞', '◡', '◟'},
}

@(rodata)
SPINNER_INTERVAL := [SpinnerKind]time.Duration {
    .DOTS = 80 * time.Millisecond,
    .LINE = 130 * time.Millisecond,
    .ARC = 100 * time.Millisecond,
}

// A one cell activity indicator on the first row of `area`, followed by an optional markup `label`. The frame shown comes from `elapsed`, so it
// spins at the same speed whatever the frame rate. It asks for frames (`ui.animating`) while it is drawn.
//
//   start: time.Tick = time.tick_now()
//   ...
//   Spinner(ui, area, time.tick_since(start), "Loading [dim]packages[/]")
Spinner :: proc(ui: ^Ui, area: tui.Rect, elapsed: time.Duration, label: string = "", options: SpinnerOptions = {}) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    UiAccess(ui, {role = .STATUS, name = label if label != "" else "spinner", rect = area})
    frames: []rune = SPINNER_FRAMES[options.kind]
    step: time.Duration = options.interval if options.interval > 0 else SPINNER_INTERVAL[options.kind]
    symbol: rune = frames[int(max(elapsed, 0) / step) % len(frames)]
    tui.TuiPut(ui.t, area.x, area.y, symbol, StylePatch(ui.theme.accent, options.style))
    ui.animating = true

    if label == "" || area.width <= 2 {
        return
    }
    pen: Pen = PenBegin(ui.t, {area.x + 2, area.y, area.width - 2, 1}, ui.glyphs[:], .ELLIPSIS, .LEFT, ui.theme.text)
    PenMarkup(&pen, label)
    PenFinish(&pen)
}

@(test)
SpinnerTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 3)
    defer UiRigDestroy(rig)

    // the frame follows the time, not the number of calls; it wraps around
    UiRigBegin(rig)
    testing.expect(t, !rig.ui.animating)
    Spinner(&rig.ui, {0, 0, 20, 1}, 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⠋")
    testing.expect(t, rig.ui.animating)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.accent.fg)
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 20, 1}, 85 * time.Millisecond)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⠙")
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 20, 1}, 805 * time.Millisecond)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⠋")

    // a negative time is the first frame; the line kind and an own interval; an own style
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 20, 1}, -time.Second, "", {kind = .LINE})
    Spinner(&rig.ui, {0, 1, 20, 1}, 3 * time.Second, "", {kind = .LINE, interval = time.Second, style = {fg = tui.COLOR_RED}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "-")
    testing.expect_value(t, UiRigRow(rig, 1), "/")
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, tui.COLOR_RED)

    // the label follows after a gap, with markup, and is cut with an ellipsis; no room for it: only the symbol
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 12, 1}, 0, "[b]Load[/] packages", {kind = .ARC})
    Spinner(&rig.ui, {0, 1, 2, 1}, 0, "label")
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "◜ Load pack…")
    testing.expect(t, .BOLD in UiRigCell(rig, 2, 0).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 1), "⠋")

    // zero size draws nothing and does not ask for frames
    UiRigBegin(rig)
    Spinner(&rig.ui, {0, 0, 0, 1}, 0, "x")
    Spinner(&rig.ui, {0, 0, 5, 0}, 0, "x")
    testing.expect(t, !rig.ui.animating)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "")
}

@(test)
SpinnerScriptTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 3)
    defer UiRigDestroy(rig)

    start: time.Tick
    draw :: proc(ui: ^Ui, data: rawptr) {
        start: ^time.Tick = cast(^time.Tick)data
        Spinner(ui, {0, 0, 20, 1}, time.tick_diff(start^, ui.now), "Loading")
        Spinner(ui, {0, 1, 20, 1}, 0)
    }
    start = time.tick_now()
    script := []Step{
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .STATUS, "Loading")
            _, bare := UiAccessFind(c.ui, .STATUS, "spinner")
            return ok && bare && node.rect == tui.Rect{0, 0, 20, 1} && !node.focusable && c.ui.animating
        }, "the spinner lists itself as a status and asks for frames"),
        Expect(proc(c: ^ScriptContext) -> bool { return TextShown(c, 0, "Loading") }, "the label is drawn"),
        // the symbol changes while time runs: the frame at the start is not the one after a second
        Wait(70),
        Expect(proc(c: ^ScriptContext) -> bool {
            first: [RIG_COLUMNS_MAX * 4]byte
            return tui.TuiRowText(c.ui.t, 0, first[:])[:3] != "⠋"
        }, "the symbol moved on"),
    }
    report: Report = ScriptRun(rig, script, draw, &start)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, failure.message)
    }
    testing.expect(t, report.ok && report.finished)
}
