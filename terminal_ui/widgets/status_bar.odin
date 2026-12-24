package widgets

import "core:testing"
import tui ".."

// What a status bar shows. Every part is optional.
StatusBarContent :: struct {
    mode: string,                                        // a badge at the far left in theme.selected: "NORMAL", "INSERT"
    left: []string,                                      // segments after the mode: a file name, a branch
    center: string,                                      // centered on the bar, if there is room between left and right
    right: []string,                                     // segments at the far right: a position, a clock
}

// The one line bar at the bottom (or top) of a screen, on the first row of `area`, in theme.status_bar. Segments are separated by `separator`.
//
// When the row is too narrow, the right side loses segments from its front, down to the last one, so put the one that matters most last; then
// the left segments are cut with a `…` or dropped; the mode badge is always drawn. The center is drawn only in the room that is left, cut to fit.
//
// Returns the part of the row nobody drew on (empty when there is a center), so key hints can go in the middle of the same bar:
//
//   free := StatusBar(ui, footer, {mode = "NORMAL", left = {"main.odin"}, right = {"12:4"}})
//   KeyHints(ui, free, hints)
StatusBar :: proc(ui: ^Ui, area: tui.Rect, bar: StatusBarContent, separator: string = " │ ") -> (free: tui.Rect) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    style: tui.Style = ui.theme.status_bar
    y: int = area.y
    tui.TuiFill(ui.t, {area.x, y, area.width, 1}, ' ', style)

    // The span still free: [x0, x1).
    x0, x1: int = area.x, area.x + area.width

    if bar.mode != "" {
        badge: tui.Style = StylePatch(style, ui.theme.selected)
        width: int = min(TextCells(bar.mode) + 2, x1 - x0)
        tui.TuiFill(ui.t, {x0, y, width, 1}, ' ', badge)
        StatusBarCut(ui, x0 + 1, y, bar.mode, badge, width - 2)
        UiAccess(ui, {role = .STATUS, name = bar.mode, text = bar.mode, rect = {x0, y, width, 1}})
        x0 += width
    }

    separator_width: int = TextCells(separator)
    right: []string = bar.right
    // A space on each side of the right group keeps it off the edge and away from what ends at x0; the left group has one before it.
    left_width: int = 1 + StatusBarWidth(bar.left, separator_width) if len(bar.left) > 0 else 0
    for len(right) > 1 && left_width + StatusBarWidth(right, separator_width) + 2 > x1 - x0 {
        right = right[1:]
    }
    if len(right) == 1 && TextCells(right[0]) + 2 > x1 - x0 {
        right = nil
    }
    if len(right) > 0 {
        width: int = StatusBarWidth(right, separator_width)
        x: int = x1 - 1 - width
        for segment, index in right {
            if index > 0 {
                x += TextDraw(ui.t, x, y, separator, style)
            }
            segment_width: int = TextDraw(ui.t, x, y, segment, style)
            UiAccess(ui, {role = .STATUS, name = segment, text = segment, rect = {x, y, segment_width, 1}})
            x += segment_width
        }
        x1 -= width + 2
    }

    if len(bar.left) > 0 && x1 - x0 > 1 {
        x: int = x0 + 1
        for segment, index in bar.left {
            if index > 0 {
                if x + separator_width >= x1 {
                    break
                }
                x += TextDraw(ui.t, x, y, separator, style)
            }
            segment_x: int = x
            x = StatusBarCut(ui, x, y, segment, style, x1 - x)
            UiAccess(ui, {role = .STATUS, name = segment, text = segment, rect = {segment_x, y, x - segment_x, 1}})
            if x >= x1 {
                break
            }
        }
        x0 = min(x + 1, x1)
    }

    if bar.center != "" {
        if x1 - x0 <= 0 {
            return
        }
        width: int = min(TextCells(bar.center), x1 - x0)
        x: int = clamp(area.x + (area.width - width) / 2, x0, x1 - width)
        StatusBarCut(ui, x, y, bar.center, style, width)
        UiAccess(ui, {role = .STATUS, name = bar.center, text = bar.center, rect = {x, y, width, 1}})
        return
    }
    if x1 > x0 {
        free = {x0, y, x1 - x0, 1}
    }
    return
}

@(private)
StatusBarWidth :: proc(segments: []string, separator_width: int) -> int {
    width: int
    for segment, index in segments {
        width += TextCells(segment) + (separator_width if index > 0 else 0)
    }
    return width
}

// Writes `text` in at most `room` cells, ending in `…` when it had to be cut. Returns the x just past what was written.
@(private)
StatusBarCut :: proc(ui: ^Ui, x: int, y: int, text: string, style: tui.Style, room: int) -> int {
    if room <= 0 {
        return x
    }
    return x + TextDrawEllipsis(ui.t, x, y, text, style, room)
}

@(test)
StatusBarTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 3)
    defer UiRigDestroy(rig)

    // everything fits: badge, left segments with separators, right segments at the edge; the rest is free
    UiRigBegin(rig)
    free: tui.Rect = StatusBar(&rig.ui, {0, 0, 40, 1}, {mode = "NORMAL", left = {"main.odin", "dev"}, right = {"12:4"}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " NORMAL  main.odin │ dev           12:4")
    testing.expect_value(t, free, tui.Rect{25, 0, 9, 1})
    testing.expect_value(t, UiRigCell(rig, 1, 0).style.bg, rig.ui.theme.selected.bg)      // the badge
    testing.expect_value(t, UiRigCell(rig, 20, 0).style.bg, rig.ui.theme.status_bar.bg)   // the bar
    testing.expect_value(t, UiRigCell(rig, 39, 0).style.bg, rig.ui.theme.status_bar.bg)   // the whole row is filled

    // a center is placed in the middle and leaves nothing free
    UiRigBegin(rig)
    free = StatusBar(&rig.ui, {0, 1, 40, 1}, {left = {"ab"}, center = "mid", right = {"cd"}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), " ab               mid                cd")
    testing.expect_value(t, free, tui.Rect{})

    // narrow: the right side loses segments from the front, then the left segments are cut with an ellipsis
    UiRigBegin(rig)
    StatusBar(&rig.ui, {0, 0, 20, 1}, {left = {"file.odin"}, right = {"a long segment", "12:4"}})
    StatusBar(&rig.ui, {0, 1, 14, 1}, {mode = "INS", left = {"file.odin", "branch"}, right = {"12:4"}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " file.odin     12:4")
    testing.expect_value(t, UiRigRow(rig, 1), " INS  f… 12:4")

    // a right segment too wide for the row is dropped; the badge is always drawn, cut to the row
    UiRigBegin(rig)
    StatusBar(&rig.ui, {0, 0, 8, 1}, {mode = "NORMAL", right = {"much too wide"}})
    StatusBar(&rig.ui, {0, 1, 4, 1}, {mode = "NORMAL"})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " NORMAL")
    testing.expect_value(t, UiRigRow(rig, 1), " N…")

    // wide characters count two cells; zero size draws nothing and has nothing free
    UiRigBegin(rig)
    StatusBar(&rig.ui, {0, 0, 12, 1}, {left = {"世界"}, right = {"端"}})
    free = StatusBar(&rig.ui, {0, 1, 0, 1}, {mode = "X"})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " 世界    端")
    testing.expect_value(t, free, tui.Rect{})
    testing.expect_value(t, UiRigRow(rig, 1), "")
}

@(test)
StatusBarScriptTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 4)
    defer UiRigDestroy(rig)

    draw :: proc(ui: ^Ui, data: rawptr) {
        free: tui.Rect = StatusBar(ui, {0, 0, 40, 1}, {mode = "NORMAL", left = {"main.odin", "dev"}, right = {"12:4"}})
        KeyHints(ui, free, {{"q", "quit"}})
        StatusBar(ui, {0, 2, 40, 1}, {left = {"ab"}, center = "mid", right = {"cd", "last"}})
    }
    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            mode, mode_ok := UiAccessFind(c.ui, .STATUS, "NORMAL")
            dev, dev_ok := UiAccessFind(c.ui, .STATUS, "dev")
            position, position_ok := UiAccessFind(c.ui, .STATUS, "12:4")
            return mode_ok && dev_ok && position_ok && mode.rect == tui.Rect{0, 0, 8, 1} && dev.rect == tui.Rect{21, 0, 3, 1} && position.rect == tui.Rect{35, 0, 4, 1}
        }, "mode, left and right segments list where they are drawn"),
        Expect(proc(c: ^ScriptContext) -> bool {
            quit, ok := UiAccessFind(c.ui, .STATUS, "q")
            return ok && quit.text == "quit" && quit.rect.x == 25
        }, "key hints in the free part of the bar are listed too"),
        Expect(proc(c: ^ScriptContext) -> bool {
            mid, ok := UiAccessFind(c.ui, .STATUS, "mid")
            _, last := UiAccessFind(c.ui, .STATUS, "last")
            return ok && last && mid.rect.x == 18 && RowHas(c, 2, "mid")
        }, "the center is listed"),
        Expect(proc(c: ^ScriptContext) -> bool { return IsFocused(c, .STATUS, "") == false }, "a status bar is never focused"),
        // a click on a segment is harmless and reaches no widget
        ClickOn(.STATUS, "main.odin"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 0, "main.odin") }, "the bar is still there"),
    }
    report: Report = ScriptRun(rig, script, draw)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}
