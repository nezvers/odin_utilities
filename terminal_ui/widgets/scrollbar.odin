package widgets

import "core:testing"
import tui ".."

SCROLLBAR_WHEEL_STEP :: 3                                // lines (or columns) one wheel notch moves

// A vertical scrollbar for content of `total` lines of which `visible` fit, drawn on the last column of `area` (give it a 1 wide area).
// The mouse clicks the track to jump, drags the thumb, or uses the wheel. `offset` is the first visible line, the memory of the caller
// and the identity of the bar; returns true when it changed.
Scrollbar :: proc(ui: ^Ui, area: tui.Rect, total: int, visible: int, offset: ^int) -> bool {
    return ScrollbarTrack(ui, area, total, visible, offset, true)
}

// The horizontal twin, drawn along the bottom row of `area`: `offset` is the first visible column. The wheel scrolls it too.
ScrollbarH :: proc(ui: ^Ui, area: tui.Rect, total: int, visible: int, offset: ^int) -> bool {
    return ScrollbarTrack(ui, area, total, visible, offset, false)
}

// Draws the track and the thumb for `offset` and reads no input. For widgets that scroll by themselves (a list, a select, a menu) and only
// need the picture. `offset` is clamped; a zero size area draws nothing.
DrawScrollTrack :: proc(ui: ^Ui, area: tui.Rect, total: int, visible: int, offset: int, vertical: bool) {
    if area.height <= 0 || area.width <= 0 {
        return
    }
    start: int = area.y if vertical else area.x
    length: int = area.height if vertical else area.width
    max_offset: int = max(total - visible, 0)
    thumb: int = ScrollbarThumb(length, total, visible)
    top: int = ScrollbarThumbTop(length, thumb, max_offset, clamp(offset, 0, max_offset))
    for cell in 0 ..< length {
        on: bool = cell >= top && cell < top + thumb
        style: tui.Style = ui.theme.scrollbar_thumb if on else ui.theme.scrollbar_track
        if vertical {
            tui.TuiPut(ui.t, area.x + area.width - 1, start + cell, '┃' if on else '│', style)
        } else {
            tui.TuiPut(ui.t, start + cell, area.y + area.height - 1, '━' if on else '─', style)
        }
    }
}

// Cells of the thumb: the share of the content that is visible, at least one cell.
@(private)
ScrollbarThumb :: proc(length: int, total: int, visible: int) -> int {
    if total <= visible {
        return length
    }
    return clamp(length * visible / max(total, 1), 1, length)
}

// The first cell of the thumb for `offset`.
@(private)
ScrollbarThumbTop :: proc(length: int, thumb: int, max_offset: int, offset: int) -> int {
    if max_offset == 0 {
        return 0
    }
    return ((length - thumb) * offset + max_offset / 2) / max_offset
}

// The offset that puts the middle of the thumb on cell `cell`.
@(private)
ScrollbarOffsetAt :: proc(cell: int, start: int, length: int, thumb: int, max_offset: int) -> int {
    travel: int = length - thumb
    if travel <= 0 {
        return 0
    }
    position: int = clamp(cell - start - thumb / 2, 0, travel)
    return (position * max_offset + travel / 2) / travel
}

@(private)
ScrollbarTrack :: proc(ui: ^Ui, area: tui.Rect, total: int, visible: int, offset: ^int, vertical: bool) -> bool {
    if area.height <= 0 || area.width <= 0 {
        return false
    }
    start: int = area.y if vertical else area.x
    length: int = area.height if vertical else area.width
    max_offset: int = max(total - visible, 0)
    thumb: int = ScrollbarThumb(length, total, visible)
    old: int = offset^

    it: EventIter
    for mouse, index in UiNextMouse(ui, offset, area, &it) {
        cell: int = mouse.y if vertical else mouse.x
        #partial switch mouse.kind {
        case .PRESS:
            if mouse.button != .LEFT {
                continue
            }
            ui.active = offset
            offset^ = ScrollbarOffsetAt(cell, start, length, thumb, max_offset)
        case .DRAG:
            if ui.active != offset {
                continue
            }
            offset^ = ScrollbarOffsetAt(cell, start, length, thumb, max_offset)
        case .RELEASE:
            if ui.active != offset {
                continue
            }
            ui.active = nil
        case .WHEEL_UP, .WHEEL_LEFT:
            offset^ -= SCROLLBAR_WHEEL_STEP
        case .WHEEL_DOWN, .WHEEL_RIGHT:
            offset^ += SCROLLBAR_WHEEL_STEP
        case:
            continue
        }
        UiConsume(ui, index)
    }
    offset^ = clamp(offset^, 0, max_offset)
    UiAccess(ui, {role = .SCROLLBAR, name = "Scrollbar" if vertical else "Scrollbar horizontal", value = f32(offset^) / f32(max_offset) if max_offset > 0 else 0, rect = area})
    DrawScrollTrack(ui, area, total, visible, offset^, vertical)
    return offset^ != old
}

@(test)
ScrollbarTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 12)
    defer UiRigDestroy(rig)

    thumb_rows :: proc(rig: ^UiRig, x: int, rows: int) -> (top: int, count: int) {
        top = -1
        for y in 0 ..< rows {
            if UiRigCell(rig, x, y).character == '┃' {
                top = y if top < 0 else top
                count += 1
            }
        }
        return
    }

    // 100 lines, 10 visible, 10 cells of track: a one cell thumb that travels the whole track
    offset: int
    area: tui.Rect = {5, 0, 1, 10}
    for pair in ([?][2]int{{0, 0}, {45, 5}, {90, 9}}) {
        offset = pair[0]
        UiRigBegin(rig)
        Scrollbar(&rig.ui, area, 100, 10, &offset)
        UiRigEnd(rig)
        top, count := thumb_rows(rig, 5, 10)
        testing.expect_value(t, top, pair[1])
        testing.expect_value(t, count, 1)
    }
    testing.expect_value(t, UiRigCell(rig, 5, 0).character, '│')

    // content that fits: the thumb fills the track, the offset stays 0
    offset = 7
    UiRigBegin(rig)
    changed: bool = Scrollbar(&rig.ui, area, 8, 10, &offset)
    UiRigEnd(rig)
    testing.expect(t, changed)
    testing.expect_value(t, offset, 0)
    _, count := thumb_rows(rig, 5, 10)
    testing.expect_value(t, count, 10)

    // half of the content visible: a thumb of half the track
    offset = 0
    UiRigBegin(rig)
    Scrollbar(&rig.ui, area, 20, 10, &offset)
    UiRigEnd(rig)
    _, count = thumb_rows(rig, 5, 10)
    testing.expect_value(t, count, 5)

    // the wheel over the bar, and a click on the track that jumps (the thumb is centered on the cell)
    offset = 10
    UiRigMouse(rig, .WHEEL_DOWN, 5, 4)
    UiRigBegin(rig)
    changed = Scrollbar(&rig.ui, area, 100, 10, &offset)
    UiRigEnd(rig)
    testing.expect(t, changed)
    testing.expect_value(t, offset, 10 + SCROLLBAR_WHEEL_STEP)
    UiRigMouse(rig, .WHEEL_UP, 5, 4)
    UiRigMouse(rig, .WHEEL_UP, 5, 4)
    UiRigBegin(rig)
    Scrollbar(&rig.ui, area, 100, 10, &offset)
    UiRigEnd(rig)
    testing.expect_value(t, offset, 10 + SCROLLBAR_WHEEL_STEP - 2 * SCROLLBAR_WHEEL_STEP)
    // a wheel outside the bar is not the bar's
    UiRigMouse(rig, .WHEEL_DOWN, 1, 4)
    UiRigBegin(rig)
    changed = Scrollbar(&rig.ui, area, 100, 10, &offset)
    UiRigEnd(rig)
    testing.expect(t, !changed)

    UiRigMouse(rig, .PRESS, 5, 9)
    UiRigBegin(rig)
    Scrollbar(&rig.ui, area, 100, 10, &offset)
    UiRigEnd(rig)
    testing.expect_value(t, offset, 90)
    testing.expect(t, rig.ui.active == &offset)
    // dragging goes on outside the bar until the button is released
    UiRigMouse(rig, .DRAG, 15, 0)
    UiRigMouse(rig, .RELEASE, 15, 0)
    UiRigBegin(rig)
    Scrollbar(&rig.ui, area, 100, 10, &offset)
    UiRigEnd(rig)
    testing.expect_value(t, offset, 0)
    testing.expect(t, rig.ui.active == nil)

    // horizontal: along the bottom row of the area
    offset = 0
    UiRigBegin(rig)
    ScrollbarH(&rig.ui, {2, 11, 10, 1}, 40, 10, &offset)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 2, 11).character, '━')
    testing.expect_value(t, UiRigCell(rig, 3, 11).character, '━')
    testing.expect_value(t, UiRigCell(rig, 4, 11).character, '─')

    // zero size areas draw nothing and report nothing
    UiRigBegin(rig)
    testing.expect(t, !Scrollbar(&rig.ui, {0, 0, 0, 5}, 100, 10, &offset))
    testing.expect(t, !ScrollbarH(&rig.ui, {0, 0, 5, 0}, 100, 10, &offset))
    DrawScrollTrack(&rig.ui, {0, 0, 0, 0}, 100, 10, 0, true)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "")

    // zero content and a track of one cell
    offset = 3
    UiRigBegin(rig)
    Scrollbar(&rig.ui, {0, 0, 1, 1}, 0, 0, &offset)
    UiRigEnd(rig)
    testing.expect_value(t, offset, 0)
    testing.expect_value(t, UiRigCell(rig, 0, 0).character, '┃')
}

@(test)
ScrollbarScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        vertical: int,
        horizontal: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        Scrollbar(ui, {9, 0, 1, 6}, 20, 6, &program.vertical)
        ScrollbarH(ui, {0, 7, 9, 1}, 30, 9, &program.horizontal)
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 12, 8)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .SCROLLBAR, "Scrollbar")
            return ok && node.value == 0 && node.rect == tui.Rect{9, 0, 1, 6} && ThingShown(c, .SCROLLBAR, "Scrollbar horizontal")
        }, "both bars list themselves"),
        Scroll(9, 2, 2),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .SCROLLBAR, "Scrollbar")
            return node.value > 0 && node.value < 1 && (cast(^Program)c.data).vertical > 0
        }, "the wheel moves the offset and the listed position"),
        Click(9, 5),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .SCROLLBAR, "Scrollbar")
            return node.value == 1 && (cast(^Program)c.data).vertical == 14
        }, "a click on the last cell goes to the end"),
        Click(0, 7),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .SCROLLBAR, "Scrollbar horizontal")
            return ok && node.value == 0 && (cast(^Program)c.data).vertical == 14
        }, "the horizontal bar answers on its own"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
