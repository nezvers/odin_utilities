package widgets

import "core:math"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import tui ".."

// Short messages in the top right corner, over everything else, that go away by themselves. Nothing allocates: the Ui holds `TOASTS_MAX` of them
// with the text copied into fixed storage (cut at `TOAST_TEXT_MAX` bytes).

TOASTS_MAX :: 6                                          // a new one beyond it drops the oldest
TOAST_TEXT_MAX :: 240
TOAST_WIDTH_MAX :: 44
TOAST_LINES_MAX :: 4

ToastKind :: enum u8 {
    INFO,
    SUCCESS,
    WARNING,
    ERROR,
}

ToastItem :: struct {
    text: [TOAST_TEXT_MAX]u8,
    length: int,
    kind: ToastKind,
    born: time.Tick,
    duration: time.Duration,
    y: f64,                                              // rows below the top margin, easing toward its place
    placed: bool,                                        // drawn at least once (`y` means something)
    moving: bool,                                        // still easing: keep drawing frames
    area: tui.Rect,                                      // where it was drawn, for clicks (empty when it was not)
}

Toasts :: struct {
    items: [TOASTS_MAX]ToastItem,
    count: int,
    tick: time.Tick,                                     // when they were last drawn, for the slide
}

@(rodata)
TOAST_ICONS := [ToastKind]rune {
    .INFO = '•',
    .SUCCESS = '✓',
    .WARNING = '!',
    .ERROR = '✗',
}

@(rodata)
TOAST_KIND_NAMES := [ToastKind]string {
    .INFO = "info",
    .SUCCESS = "success",
    .WARNING = "warning",
    .ERROR = "error",
}

@(rodata)
TOAST_DURATIONS := [ToastKind]time.Duration {
    .INFO = 4 * time.Second,
    .SUCCESS = 4 * time.Second,
    .WARNING = 6 * time.Second,
    .ERROR = 8 * time.Second,
}

// Shows a message (markup is understood) for `duration` (0: 4 s, warnings 6 s, errors 8 s). Several stack, the oldest on top; when one goes away
// the ones below slide up. A click on one dismisses it, and goes no further. Call it on any frame, when a save finishes for instance:
//
//   if saved { Toast(&ui, "Saved [b]notes.txt[/]", .SUCCESS) }
//
// They expire and slide without input, so wait for input with `UiTimeout(&ui, ms)` while any shows.
Toast :: proc(ui: ^Ui, message: string, kind: ToastKind = .INFO, duration: time.Duration = 0) {
    toasts: ^Toasts = &ui.toasts
    if toasts.count == TOASTS_MAX {
        copy(toasts.items[:], toasts.items[1:])
        toasts.count -= 1
    }
    item: ^ToastItem = &toasts.items[toasts.count]
    toasts.count += 1
    item^ = {kind = kind, born = ui.now, duration = duration if duration > 0 else TOAST_DURATIONS[kind]}
    item.length = TextCopyCut(item.text[:], message)
}

// Copies as much of `text` as fits into `into` without cutting a character in two; returns the bytes copied.
@(private)
TextCopyCut :: proc(into: []u8, text: string) -> int {
    length: int = min(len(text), len(into))
    for length > 0 && length < len(text) && !utf8.rune_start(text[length]) {
        length -= 1
    }
    return copy(into, text[:length])
}

// How many toasts are alive.
ToastCount :: proc(ui: ^Ui) -> int {
    return ui.toasts.count
}

// Milliseconds the program can wait for input before the toasts need another frame (to slide or to go away), at most `wait_ms` (-1: no limit).
ToastsTimeout :: proc(ui: ^Ui, wait_ms: int) -> int {
    need: int = -1
    for &item in ui.toasts.items[:ui.toasts.count] {
        milliseconds: int = 16                           // a frame at 60 fps while sliding
        if !item.moving {
            left: time.Duration = item.duration - time.tick_diff(item.born, ui.now)
            milliseconds = max(int(math.ceil(time.duration_milliseconds(left))), 0) + 1
        }
        need = milliseconds if need < 0 else min(need, milliseconds)
    }
    switch {
    case need < 0:
        return wait_ms
    case wait_ms < 0:
        return need
    }
    return min(need, wait_ms)
}

// Whether a toast drawn last frame covers the cell.
ToastAt :: proc(ui: ^Ui, x: int, y: int) -> bool {
    for &item in ui.toasts.items[:ui.toasts.count] {
        if tui.TuiRectContains(item.area, x, y) {
            return true
        }
    }
    return false
}

// A press on a toast drawn last frame dismisses it; every mouse event over one is marked used, so the widgets under it never see it. Called by
// `UiBegin`, with all the events of the frame (the indices are the ones of `handled_store`).
ToastsBegin :: proc(ui: ^Ui, events: []tui.Event) {
    toasts: ^Toasts = &ui.toasts
    for event, index in events {
        mouse, is_mouse := event.(tui.Mouse)
        if !is_mouse {
            continue
        }
        for slot in 0 ..< toasts.count {
            if !tui.TuiRectContains(toasts.items[slot].area, mouse.x, mouse.y) {
                continue
            }
            if mouse.kind == .PRESS && mouse.button == .LEFT {
                copy(toasts.items[slot:], toasts.items[slot + 1:toasts.count])
                toasts.count -= 1
            }
            ui.handled_store[index] = true
            break
        }
    }
}

// Drops the expired toasts and draws the rest; called by `UiEnd`.
ToastsDraw :: proc(ui: ^Ui) {
    toasts: ^Toasts = &ui.toasts
    kept: int
    for item in toasts.items[:toasts.count] {
        if time.tick_diff(item.born, ui.now) < item.duration {
            toasts.items[kept] = item
            kept += 1
        }
    }
    toasts.count = kept
    dt: f64 = clamp(time.duration_seconds(time.tick_diff(toasts.tick, ui.now)), 0, 0.1)
    toasts.tick = ui.now
    if toasts.count == 0 {
        return
    }

    screen: tui.Rect = tui.TuiScreenRect(ui.t)
    width_max: int = min(TOAST_WIDTH_MAX, screen.width - 2)
    slot_row: int
    body: tui.Style = StylePatch(ui.theme.modal, ui.theme.text)
    for &item in toasts.items[:toasts.count] {
        item.area = {}
        if width_max < 5 {
            continue                                     // no room for a toast at all
        }
        message: string = string(item.text[:item.length])
        // The border and the icon with a space take 4 cells; up to TOAST_LINES_MAX lines of text.
        text_width: int = clamp(MarkupWidth(ui.glyphs[:], message), min(8, width_max - 4), width_max - 4)
        measure: Pen = PenBegin(nil, {0, 0, text_width, 0}, ui.glyphs[:], .WORD)
        PenMarkup(&measure, message)
        lines: int = clamp(PenFinish(&measure), 1, TOAST_LINES_MAX)
        width: int = text_width + 4
        height: int = lines + 2

        target: f64 = f64(slot_row)
        slot_row += height
        if !item.placed {
            item.y, item.placed = target, true
        } else {
            item.y += (target - item.y) * (1 - math.exp(-dt * 14))
            if abs(target - item.y) < 0.05 {
                item.y = target
            }
        }
        item.moving = item.y != target
        if item.moving {
            ui.animating = true
        }

        rect: tui.Rect = {screen.x + screen.width - 1 - width, screen.y + 1 + int(math.round(item.y)), width, height}
        if rect.y + rect.height > screen.y + screen.height {
            continue                                     // no room below: it waits its turn
        }
        item.area = rect
        UiAccess(ui, {role = .TOAST, name = TOAST_KIND_NAMES[item.kind], text = message, rect = rect})
        kind_style: tui.Style = ui.theme.info
        switch item.kind {
        case .INFO:
            kind_style = ui.theme.info
        case .SUCCESS:
            kind_style = ui.theme.success
        case .WARNING:
            kind_style = ui.theme.warning
        case .ERROR:
            kind_style = ui.theme.error
        }
        inner: tui.Rect = Box(ui, rect, "", {style = kind_style, fill = ui.theme.modal})
        tui.TuiPut(ui.t, inner.x, inner.y, TOAST_ICONS[item.kind], StylePatch(ui.theme.modal, kind_style))
        pen: Pen = PenBegin(ui.t, {inner.x + 2, inner.y, inner.width - 2, inner.height}, ui.glyphs[:], .WORD, base = body)
        PenMarkup(&pen, message)
        PenFinish(&pen)
    }
}

@(private)
ToastTestStart :: proc(rig: ^UiRig, columns: int, rows: int) {
    UiRigInit(rig, columns, rows)
    rig.ui.now = time.tick_now()
}

@(test)
ToastTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    ToastTestStart(rig, 40, 12)
    defer UiRigDestroy(rig)

    UiRigBegin(rig)
    Toast(&rig.ui, "[b]Saved[/]", .SUCCESS)
    UiRigEnd(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 1)
    // a toast shows from the frame after it was asked for; the first frame has not drawn it yet only if asked after UiEnd
    UiRigBegin(rig)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "                           ╭──────────╮")
    testing.expect_value(t, UiRigRow(rig, 2), "                           │✓ Saved   │")
    testing.expect_value(t, UiRigRow(rig, 3), "                           ╰──────────╯")
    testing.expect(t, ToastAt(&rig.ui, 30, 2))
    testing.expect(t, !ToastAt(&rig.ui, 5, 2))
    testing.expect_value(t, UiRigCell(rig, 27, 1).style.fg, THEME_DEFAULT.success.fg)
    testing.expect(t, .BOLD in UiRigCell(rig, 30, 2).style.attrs)
}

@(test)
ToastExpiryTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    ToastTestStart(rig, 40, 12)
    defer UiRigDestroy(rig)

    UiRigBegin(rig)
    Toast(&rig.ui, "short", .INFO, 2 * time.Second)
    Toast(&rig.ui, "oops", .ERROR)                       // errors stay 8 s
    UiRigEnd(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 2)

    rig.ui.now = time.tick_add(rig.ui.now, time.Second + 900 * time.Millisecond)
    UiRigBegin(rig)
    UiRigEnd(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 2)      // 1.9 s: both are there
    testing.expect(t, UiTimeout(&rig.ui, 5000) <= 101)   // the first is due in 100 ms

    rig.ui.now = time.tick_add(rig.ui.now, 200 * time.Millisecond)
    UiRigBegin(rig)
    UiRigEnd(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 1)      // 2.1 s: the short one is gone

    rig.ui.now = time.tick_add(rig.ui.now, 8 * time.Second)
    UiRigBegin(rig)
    UiRigEnd(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 0)
    testing.expect_value(t, UiTimeout(&rig.ui, 1000), 1000)
    testing.expect_value(t, UiTimeout(&rig.ui, -1), -1)
    testing.expect_value(t, UiRigRow(rig, 2), "")
}

@(test)
ToastStackTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    ToastTestStart(rig, 40, 12)
    defer UiRigDestroy(rig)

    UiRigBegin(rig)
    Toast(&rig.ui, "first", .INFO, 300 * time.Millisecond)
    Toast(&rig.ui, "second", .WARNING)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 2), "                           │• first   │")
    testing.expect_value(t, UiRigRow(rig, 5), "                           │! second  │")   // below the first: 3 rows each

    // the first one expires; the second slides up over a few frames
    for _ in 0 ..< 3 {
        rig.ui.now = time.tick_add(rig.ui.now, 100 * time.Millisecond)
        UiRigBegin(rig)
        UiRigEnd(rig)
    }
    testing.expect(t, ToastCount(&rig.ui) == 1)
    testing.expect(t, rig.ui.animating)
    testing.expect_value(t, UiTimeout(&rig.ui, 1000), 16)
    for _ in 0 ..< 10 {
        rig.ui.now = time.tick_add(rig.ui.now, 100 * time.Millisecond)
        UiRigBegin(rig)
        UiRigEnd(rig)
    }
    testing.expect_value(t, UiRigRow(rig, 2), "                           │! second  │")
    testing.expect(t, !rig.ui.animating)

    // more than the capacity: the oldest are dropped
    for index in 0 ..< TOASTS_MAX + 2 {
        message: [1]u8 = {u8('a' + index)}
        Toast(&rig.ui, string(message[:]))
    }
    testing.expect_value(t, ToastCount(&rig.ui), TOASTS_MAX)
    testing.expect_value(t, string(rig.ui.toasts.items[0].text[:1]), "c")

    // a message too long for the storage is cut between characters
    long: [400]u8
    for index in 0 ..< 200 {
        long[index * 2], long[index * 2 + 1] = 0xc3, 0xa9    // é
    }
    Toast(&rig.ui, string(long[:]))
    last: ^ToastItem = &rig.ui.toasts.items[rig.ui.toasts.count - 1]
    testing.expect(t, last.length <= TOAST_TEXT_MAX && last.length % 2 == 0)
    testing.expect(t, utf8.valid_string(string(last.text[:last.length])))
}

@(test)
ToastClickTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    ToastTestStart(rig, 40, 12)
    defer UiRigDestroy(rig)

    UiRigBegin(rig)
    Toast(&rig.ui, "one", .INFO)
    Toast(&rig.ui, "two", .INFO)
    UiRigEnd(rig)
    UiRigBegin(rig)
    UiRigEnd(rig)

    // the pointer over a toast hovers nothing under it
    UiRigMouse(rig, .MOVE, 30, 2)
    UiRigBegin(rig)
    _, _, hovered := UiHover(&rig.ui, rig, {0, 0, 40, 12})
    testing.expect(t, !hovered)
    UiRigEnd(rig)
    UiRigMouse(rig, .MOVE, 3, 8)
    UiRigBegin(rig)
    _, _, hovered = UiHover(&rig.ui, rig, {0, 0, 40, 12})
    testing.expect(t, hovered)
    UiRigEnd(rig)

    // a click beside a toast changes nothing and reaches the program
    UiRigMouse(rig, .PRESS, 3, 8)
    UiRigBegin(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 2)
    it: EventIter
    _, any := UiUnhandled(&rig.ui, &it)
    testing.expect(t, any)
    UiRigEnd(rig)

    // a click on the first one dismisses it and no widget sees the click; the second slides up
    UiRigMouse(rig, .PRESS, 30, 2)
    UiRigBegin(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 1)
    it = {}
    _, any = UiUnhandled(&rig.ui, &it)
    testing.expect(t, !any)
    UiRigEnd(rig)
    testing.expect_value(t, string(rig.ui.toasts.items[0].text[:3]), "two")

    // a right click over a toast is also kept from the widgets, but does not dismiss (once the second one has slid up under the pointer)
    for _ in 0 ..< 10 {
        rig.ui.now = time.tick_add(rig.ui.now, 100 * time.Millisecond)
        UiRigBegin(rig)
        UiRigEnd(rig)
    }
    UiRigMouse(rig, .PRESS, 30, 2, .RIGHT)
    UiRigBegin(rig)
    testing.expect_value(t, ToastCount(&rig.ui), 1)
    it = {}
    _, any = UiUnhandled(&rig.ui, &it)
    testing.expect(t, !any)
    UiRigEnd(rig)
}

@(test)
ToastScriptTest :: proc(t: ^testing.T) {
    draw :: proc(ui: ^Ui, data: rawptr) {
        asked: ^bool = cast(^bool)data
        if !asked^ {
            asked^ = true
            Toast(ui, "Saved notes", .SUCCESS)
        }
    }
    asked: bool
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    ToastTestStart(rig, 40, 12)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(3),
        Expect(proc(c: ^ScriptContext) -> bool { node, ok := UiAccessFind(c.ui, .TOAST, "success"); return ok && node.text == "Saved notes" }, "the toast lists its kind and message"),
        Expect(proc(c: ^ScriptContext) -> bool { return TextShown(c, 0, "Saved notes") }, "and shows it"),
        ClickOn(.TOAST, "success"),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return !ThingShown(c, .TOAST, "") }, "a click dismissed it"),
    }
    report: Report = ScriptRun(rig, script, draw, &asked)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
