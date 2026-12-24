package widgets

import "core:math"
import "core:testing"
import "core:time"
import tui ".."

// A short text that opens next to a widget once the pointer has rested on it, over everything else.

TOOLTIP_DELAY :: 500 * time.Millisecond                  // how long the pointer rests before the tooltip opens
TOOLTIP_WIDTH_MAX :: 40
TOOLTIP_TEXT_MAX :: 240

// The tooltip the pointer is waiting for or looking at. It lives in the Ui; the text is copied here because the caller's string may be gone by
// the time `UiEnd` draws it.
TooltipMemory :: struct {
    id: rawptr,                                          // the widget under the pointer that has a tooltip
    since: time.Tick,                                    // when the pointer came to rest on it
    delay: time.Duration,
    shown: bool,
    closed: bool,                                        // dismissed by a key or a click, until the pointer leaves
    seen: bool,                                          // `Tooltip` was called this frame (otherwise the pointer left)
    open: bool,                                          // draw it at the end of this frame
    anchor: tui.Rect,
    text: [TOOLTIP_TEXT_MAX]u8,
    length: int,
}

// Opens `text` (markup is understood) next to `area` once the pointer has rested there for `delay`. It goes under the area, above it when there
// is no room below, and shifts left to stay on the screen; long text wraps at `TOOLTIP_WIDTH_MAX` cells. The pointer leaving closes it, and so
// does any key, click or wheel (until the pointer has left and come back). Call it right after the widget it explains, with that widget's state:
//
//   if Button(&ui, row, "Save", &save) { ... }
//   Tooltip(&ui, &save, row, "Write the file ([b]Ctrl+S[/])")
//
// `id` only tells tooltips apart (anything with a stable address does for a widget without state). For a tall widget pass the row the text is
// about, not the whole area. It needs mouse motion like hover does, and shows nothing under a modal, an open popup or a toast, or while another
// widget is dragged. It opens without any input: wait with `UiTimeout`.
Tooltip :: proc(ui: ^Ui, id: rawptr, area: tui.Rect, text: string, delay: time.Duration = TOOLTIP_DELAY) {
    if id == nil || text == "" || !UiPointerOn(ui, id, area) {
        return
    }
    memory: ^TooltipMemory = &ui.tooltip
    memory.seen = true
    if memory.id != id {
        memory^ = {id = id, since = ui.now, seen = true}
    }
    memory.delay = delay
    switch {
    case ui.pointer_acted:
        memory.closed, memory.shown = true, false
    case ui.pointer_moved && !memory.shown:
        memory.since = ui.now                            // not resting yet
    }
    if !memory.closed && time.tick_diff(memory.since, ui.now) >= delay {
        memory.shown = true
    }
    if memory.shown {
        memory.open = true
        memory.anchor = tui.TuiRectIntersect(area, tui.TuiClipRect(ui.t))
        memory.length = TextCopyCut(memory.text[:], text)
    }
}

// Milliseconds the program can wait for input before a tooltip is due, at most `wait_ms` (-1: no limit).
TooltipTimeout :: proc(ui: ^Ui, wait_ms: int) -> int {
    memory: ^TooltipMemory = &ui.tooltip
    if memory.id == nil || memory.shown || memory.closed {
        return wait_ms
    }
    left: time.Duration = memory.delay - time.tick_diff(memory.since, ui.now)
    need: int = max(int(math.ceil(time.duration_milliseconds(left))), 0) + 1
    return need if wait_ms < 0 else min(need, wait_ms)
}

// What this frame's events mean to a tooltip: the pointer moved (it is not resting), or something was pressed, clicked, scrolled or typed (it
// closes). `UiTrackPointer` sets the pointer flags too but nothing clears them between frames, so they are decided from the events of this frame
// here; `UiBegin` calls it.
TooltipBegin :: proc(ui: ^Ui, events: []tui.Event) {
    ui.pointer_moved, ui.pointer_acted = false, false
    for event in events {
        #partial switch value in event {
        case tui.Key:
            ui.pointer_acted = true
        case tui.Mouse:
            if value.kind == .MOVE {
                ui.pointer_moved = true
            } else {
                ui.pointer_acted = true
            }
        }
    }
}

// Draws the open tooltip; called by `UiEnd`, which also forgets the one of a widget the pointer is no longer on.
TooltipDraw :: proc(ui: ^Ui) {
    memory: ^TooltipMemory = &ui.tooltip
    if !memory.seen {
        memory^ = {}
    }
    memory.seen = false
    if !memory.open {
        return
    }
    memory.open = false
    screen: tui.Rect = tui.TuiScreenRect(ui.t)
    width_max: int = min(TOOLTIP_WIDTH_MAX, screen.width)
    if width_max < 3 {
        return
    }
    text: string = string(memory.text[:memory.length])
    // A cell of padding on each side of the text; as wide as its longest line once wrapped.
    measure: Pen = PenBegin(nil, {0, 0, width_max - 2, 0}, ui.glyphs[:], .WORD)
    PenMarkup(&measure, text)
    lines: int = max(PenFinish(&measure), 1)
    width: int = clamp(measure.max_width, 1, width_max - 2) + 2
    rect: tui.Rect = TooltipPlace(screen, memory.anchor, width, lines)

    UiAccess(ui, {role = .TOOLTIP, name = "tooltip", text = text, rect = rect})
    tui.TuiFill(ui.t, rect, ' ', ui.theme.tooltip)
    pen: Pen = PenBegin(ui.t, {rect.x + 1, rect.y, rect.width - 2, rect.height}, ui.glyphs[:], .WORD, base = ui.theme.tooltip)
    PenMarkup(&pen, text)
    PenFinish(&pen)
}

// Under the anchor, or above it when it does not fit below, shifted left to stay on the screen.
@(private)
TooltipPlace :: proc(screen: tui.Rect, anchor: tui.Rect, width: int, height: int) -> tui.Rect {
    rect: tui.Rect = {anchor.x, anchor.y + anchor.height, min(width, screen.width), min(height, screen.height)}
    if rect.y + rect.height > screen.y + screen.height {
        rect.y = anchor.y - rect.height
    }
    rect.x = max(min(rect.x, screen.x + screen.width - rect.width), screen.x)
    rect.y = max(min(rect.y, screen.y + screen.height - rect.height), screen.y)
    return rect
}

@(private)
TooltipTestFrame :: proc(rig: ^UiRig, area: tui.Rect, text: string) {
    UiRigBegin(rig)
    Tooltip(&rig.ui, rig, area, text)
    UiRigEnd(rig)
}

@(test)
TooltipTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 12)
    defer UiRigDestroy(rig)
    rig.ui.now = time.tick_now()
    area: tui.Rect = {2, 2, 10, 1}

    // the pointer arrives: nothing yet
    UiRigMouse(rig, .MOVE, 3, 2)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "")
    testing.expect_value(t, UiTimeout(&rig.ui, 5000), 501)
    rig.ui.now = time.tick_add(rig.ui.now, 300 * time.Millisecond)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "")
    testing.expect_value(t, UiTimeout(&rig.ui, 5000), 201)

    // moving before it opens starts the wait again
    rig.ui.now = time.tick_add(rig.ui.now, 150 * time.Millisecond)
    UiRigMouse(rig, .MOVE, 4, 2)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    rig.ui.now = time.tick_add(rig.ui.now, 400 * time.Millisecond)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "")

    // it opens after the pointer rested, without any input, under the area
    rig.ui.now = time.tick_add(rig.ui.now, 200 * time.Millisecond)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "   Save file")
    testing.expect_value(t, UiRigCell(rig, 3, 3).style.bg, THEME_DEFAULT.tooltip.bg)
    testing.expect(t, .BOLD in UiRigCell(rig, 8, 3).style.attrs)
    testing.expect(t, .BOLD not_in UiRigCell(rig, 3, 3).style.attrs)
    testing.expect_value(t, UiTimeout(&rig.ui, 5000), 5000)

    // it stays while the pointer moves inside, and goes when the pointer leaves
    UiRigMouse(rig, .MOVE, 5, 2)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "   Save file")
    UiRigMouse(rig, .MOVE, 30, 9)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "")

    // back on the widget it waits again; a click closes it for as long as the pointer stays
    UiRigMouse(rig, .MOVE, 3, 2)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    rig.ui.now = time.tick_add(rig.ui.now, 600 * time.Millisecond)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "   Save file")
    UiRigMouse(rig, .PRESS, 3, 2)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "")
    rig.ui.now = time.tick_add(rig.ui.now, 2 * time.Second)
    TooltipTestFrame(rig, area, "Save [b]file[/]")
    testing.expect_value(t, UiRigRow(rig, 3), "")

    // a key closes it too
    UiRigMouse(rig, .MOVE, 30, 9)
    TooltipTestFrame(rig, area, "x")
    UiRigMouse(rig, .MOVE, 3, 2)
    TooltipTestFrame(rig, area, "Save")
    rig.ui.now = time.tick_add(rig.ui.now, 600 * time.Millisecond)
    TooltipTestFrame(rig, area, "Save")
    testing.expect_value(t, UiRigRow(rig, 3), "   Save")
    UiRigKey(rig, .CHARACTER, 'a')
    TooltipTestFrame(rig, area, "Save")
    testing.expect_value(t, UiRigRow(rig, 3), "")
}

@(test)
TooltipPlaceTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 12)
    defer UiRigDestroy(rig)
    rig.ui.now = time.tick_now()

    // no room below the widget on the last row: above it; at the right edge: shifted left; over what was drawn before
    area: tui.Rect = {36, 11, 4, 1}
    UiRigMouse(rig, .MOVE, 37, 11)
    UiRigBegin(rig)
    tui.TuiText(&rig.screen, 20, 10, "XXXXXXXXXXXXXXXXXXXX", {})
    Tooltip(&rig.ui, rig, area, "Hello you", 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 10), "                    XXXXXXXXX Hello you")
    testing.expect_value(t, UiRigRow(rig, 11), "")

    // long text wraps at the width limit
    UiRigMouse(rig, .MOVE, 3, 2)
    UiRigBegin(rig)
    Tooltip(&rig.ui, rig, {2, 2, 4, 1}, "aaaa bbbb cccc dddd eeee ffff gggg hhhh iiii jjjj", 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "   aaaa bbbb cccc dddd eeee ffff gggg")
    testing.expect_value(t, UiRigRow(rig, 4), "   hhhh iiii jjjj")
}

@(test)
TooltipBlockedTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 12)
    defer UiRigDestroy(rig)
    rig.ui.now = time.tick_now()
    area: tui.Rect = {2, 2, 10, 1}
    open: bool = true

    // under a modal the pointer is held: no tooltip, however long it rests
    UiRigMouse(rig, .MOVE, 3, 2)
    for _ in 0 ..< 3 {
        UiRigBegin(rig)
        Tooltip(&rig.ui, rig, area, "hidden", 0)
        _ = Modal(&rig.ui, {20, 5, 10, 4}, &open)
        UiRigEnd(rig)
        rig.ui.now = time.tick_add(rig.ui.now, time.Second)
    }
    testing.expect_value(t, UiRigRow(rig, 3), "")

    // no text, no id: nothing to show
    open = false
    UiRigBegin(rig)
    UiRigEnd(rig)
    UiRigBegin(rig)
    Tooltip(&rig.ui, rig, area, "", 0)
    Tooltip(&rig.ui, nil, area, "x", 0)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "")
}

@(test)
TooltipScriptTest :: proc(t: ^testing.T) {
    button: ButtonState
    draw :: proc(ui: ^Ui, data: rawptr) {
        button: ^ButtonState = cast(^ButtonState)data
        area: tui.Rect = {2, 2, 10, 1}
        Button(ui, area, "Save", button)
        Tooltip(ui, button, area, "Write the file")
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 12)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return !ThingShown(c, .TOOLTIP, "") }, "no tooltip before the pointer rests"),
        MoveOn(.BUTTON, "Save"),
        WaitUntil(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .TOOLTIP, "") }, "the tooltip opens", 60),
        Expect(proc(c: ^ScriptContext) -> bool { node, _ := UiAccessFind(c.ui, .TOOLTIP, ""); return node.text == "Write the file" && TextShown(c, 0, "Write the file") }, "it lists its text and shows it"),
        MoveTo(30, 9),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return !ThingShown(c, .TOOLTIP, "") }, "it goes with the pointer"),
    }
    report: Report = ScriptRun(rig, script, draw, &button)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
