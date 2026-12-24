package widgets

import "core:fmt"
import "core:testing"
import tui ".."

// Where a scroll view is scrolled to.
ScrollViewState :: struct {
    x, y: int,                                           // the content cell shown at the top left of the viewport
}

// A viewport onto content larger than `area`, `width` x `height` cells (0 for either: as wide or as tall as the viewport). Returns where
// the content is on screen, shifted by the scroll offset: draw into it, then call ScrollViewEnd. Drawing is clipped to the viewport (a clip
// of the Tui, so ScrollViewEnd must follow), and mouse events outside it do not reach the widgets inside.
//
// Scrollbars appear along the right and bottom edges when the content overflows. While focused: Up Down Left Right PageUp PageDown Home End.
// The wheel scrolls it anywhere over the viewport (Shift+wheel sideways), so widgets inside that scroll themselves do it with the keyboard;
// clicking it focuses it, unless a widget inside takes the click.
//
//   content := ScrollView(&ui, area, &view, 0, 40)
//   ... draw into content ...
//   ScrollViewEnd(&ui)
ScrollView :: proc(ui: ^Ui, area: tui.Rect, state: ^ScrollViewState, width: int, height: int) -> (content: tui.Rect) {
    // Each scrollbar takes a line from the viewport, which can make the other one necessary; settles within three rounds.
    vertical_bar: bool
    horizontal_bar: bool
    view: tui.Rect = area
    for _ in 0 ..< 3 {
        view = area
        if vertical_bar {
            view.width -= 1
        }
        if horizontal_bar {
            view.height -= 1
        }
        vertical_bar = height > view.height
        horizontal_bar = width > view.width
    }
    view.width, view.height = max(view.width, 0), max(view.height, 0)
    total_width: int = width if width > 0 else view.width
    total_height: int = height if height > 0 else view.height
    max_x: int = max(total_width - view.width, 0)
    max_y: int = max(total_height - view.height, 0)
    page: int = max(view.height - 1, 1)

    key_it: EventIter
    for key, index in UiNextKey(ui, state, &key_it) {
        used: bool = true
        #partial switch key.code {
        case .UP:
            state.y -= 1
        case .DOWN:
            state.y += 1
        case .LEFT:
            state.x -= 1
        case .RIGHT:
            state.x += 1
        case .PAGE_UP:
            state.y -= page
        case .PAGE_DOWN:
            state.y += page
        case .HOME:
            state.y = 0
        case .END:
            state.y = max_y
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
        }
    }
    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, nil, view, &mouse_it) {
        #partial switch mouse.kind {
        case .WHEEL_UP, .WHEEL_DOWN, .WHEEL_LEFT, .WHEEL_RIGHT:
            sideways: bool = .SHIFT in mouse.modifiers
            step: int = SCROLLBAR_WHEEL_STEP
            #partial switch mouse.kind {
            case .WHEEL_UP:
                if sideways {
                    state.x -= step
                } else {
                    state.y -= step
                }
            case .WHEEL_DOWN:
                if sideways {
                    state.x += step
                } else {
                    state.y += step
                }
            case .WHEEL_LEFT:
                state.x -= step
            case .WHEEL_RIGHT:
                state.x += step
            }
            UiConsume(ui, index)
        case .PRESS:
            UiFocus(ui, state)                           // left for a widget inside to take back
        }
    }
    state.x = clamp(state.x, 0, max_x)
    state.y = clamp(state.y, 0, max_y)
    UiAccess(ui, {role = .VIEW, name = "Scroll view", value = f32(state.y) / f32(max_y) if max_y > 0 else 0, rect = view, focusable = true, focused = UiFocused(ui, state)})

    if vertical_bar {
        Scrollbar(ui, {view.x + view.width, view.y, 1, view.height}, total_height, view.height, &state.y)
    }
    if horizontal_bar {
        ScrollbarH(ui, {view.x, view.y + view.height, view.width, 1}, total_width, view.width, &state.x)
    }

    tui.TuiClip(ui.t, view)
    return {view.x - state.x, view.y - state.y, total_width, total_height}
}

// Ends the scroll view begun before: drawing is no longer clipped to its viewport.
ScrollViewEnd :: proc(ui: ^Ui) {
    tui.TuiClipEnd(ui.t)
}

@(test)
ScrollViewTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    state: ScrollViewState
    area: tui.Rect = {2, 1, 10, 4}
    // draws 12 lines of the content, the fourth marked, and returns where the content is
    frame :: proc(rig: ^UiRig, area: tui.Rect, state: ^ScrollViewState, width: int, height: int) -> tui.Rect {
        UiRigBegin(rig)
        content: tui.Rect = ScrollView(&rig.ui, area, state, width, height)
        for line in 0 ..< 12 {
            tui.TuiText(rig.ui.t, content.x, content.y + line, "L-0123456789" if line == 3 else "line-0123456789", {})
        }
        ScrollViewEnd(&rig.ui)
        // drawn after the view: not cut by it
        tui.TuiText(rig.ui.t, 0, 9, "after", {})
        UiRigEnd(rig)
        return content
    }

    // content taller than the view: a scrollbar on the right, drawing is cut to the viewport
    content: tui.Rect = frame(rig, area, &state, 0, 12)
    testing.expect_value(t, content, tui.Rect{2, 1, 9, 12})
    testing.expect_value(t, UiRigRow(rig, 0), "")
    testing.expect_value(t, UiRigRow(rig, 1), "  line-0123┃")
    testing.expect_value(t, UiRigRow(rig, 4), "  L-0123456│")
    testing.expect_value(t, UiRigRow(rig, 5), "")
    testing.expect_value(t, UiRigRow(rig, 9), "after")

    // keys scroll while the view has the focus, and only then
    UiRigKey(rig, .DOWN)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 0)
    UiFocus(&rig.ui, &state)
    UiRigKey(rig, .DOWN)
    content = frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 1)
    testing.expect_value(t, content.y, 0)
    UiRigKey(rig, .PAGE_DOWN)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 4)
    UiRigKey(rig, .END)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 8)
    UiRigKey(rig, .PAGE_DOWN)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 8)
    UiRigKey(rig, .PAGE_UP)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 5)
    UiRigKey(rig, .HOME)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 0)
    // the thumb moved with it
    UiRigKey(rig, .END)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, UiRigCell(rig, 11, 4).character, '┃')

    // the wheel works without focus; outside the view it is not ours
    state = {}
    UiFocus(&rig.ui, nil)
    UiRigMouse(rig, .WHEEL_DOWN, 4, 2)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 3)
    UiRigMouse(rig, .WHEEL_UP, 25, 8)
    frame(rig, area, &state, 0, 12)
    testing.expect_value(t, state.y, 3)
    // a click focuses the view
    UiRigMouse(rig, .PRESS, 4, 2)
    frame(rig, area, &state, 0, 12)
    testing.expect(t, UiFocused(&rig.ui, &state))

    // wide content: a bar along the bottom too, which takes a line of the view
    state = {}
    content = frame(rig, area, &state, 20, 12)
    testing.expect_value(t, content, tui.Rect{2, 1, 20, 12})
    testing.expect_value(t, UiRigCell(rig, 2, 4).character, '━')
    testing.expect_value(t, UiRigCell(rig, 11, 1).character, '┃')
    testing.expect_value(t, UiRigRow(rig, 1), "  line-0123┃")
    UiRigKey(rig, .RIGHT)
    UiRigKey(rig, .RIGHT)
    frame(rig, area, &state, 20, 12)
    testing.expect_value(t, state.x, 2)
    // Shift+wheel goes sideways
    UiRigPush(rig, tui.Mouse{kind = .WHEEL_DOWN, button = .NONE, x = 4, y = 2, modifiers = {.SHIFT}})
    frame(rig, area, &state, 20, 12)
    testing.expect_value(t, state.x, 5)
    UiRigMouse(rig, .WHEEL_RIGHT, 4, 2)
    frame(rig, area, &state, 20, 12)
    testing.expect_value(t, state.x, 8)
    testing.expect_value(t, UiRigRow(rig, 1), "  3456789  ┃")
    // the offset is clamped to the content
    state.x = 100
    state.y = 100
    frame(rig, area, &state, 20, 12)
    testing.expect_value(t, state.x, 11)
    testing.expect_value(t, state.y, 9)

    // content that fits: no bars, offsets pinned to 0
    state = {
        x = 3,
        y = 3,
    }
    content = frame(rig, area, &state, 5, 2)
    testing.expect_value(t, content, tui.Rect{2, 1, 5, 2})
    testing.expect_value(t, UiRigCell(rig, 12, 1).character, ' ')

    // zero size area: nothing drawn, the clip is still balanced
    state = {}
    content = frame(rig, {0, 0, 0, 0}, &state, 0, 12)
    testing.expect_value(t, content.width, 0)
    testing.expect_value(t, UiRigRow(rig, 0), "")
    testing.expect_value(t, rig.screen.clip_count, 0)
}

@(test)
ScrollViewScriptTest :: proc(t: ^testing.T) {
    state: ScrollViewState
    draw :: proc(ui: ^Ui, data: rawptr) {
        state: ^ScrollViewState = cast(^ScrollViewState)data
        content: tui.Rect = ScrollView(ui, {1, 1, 10, 4}, state, 10, 12)
        for line in 0 ..< 12 {
            tui.TuiText(ui.t, content.x, content.y + line, fmt.tprintf("row %d", line), {})
        }
        ScrollViewEnd(ui)
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 14, 7)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .VIEW, "Scroll view")
            return ok && node.value == 0 && node.focusable && ThingShown(c, .SCROLLBAR, "Scrollbar")
        }, "the view and its scrollbar list themselves"),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 1, "row 0") }, "the first row is drawn"),
        Scroll(3, 2, 2),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Scroll view")
            return node.value > 0 && node.value < 1 && RowHas(c, 1, "row 6")
        }, "the wheel scrolls six rows"),
        ClickOn(.VIEW, "Scroll view"),
        Key(.END),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Scroll view")
            return IsFocused(c, .VIEW, "Scroll view") && node.value == 1 && TextShown(c, 0, "row 11")
        }, "End shows the last row"),
        Key(.HOME),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 1, "row 0") }, "Home shows the first row"),
    }
    report: Report = ScriptRun(rig, script, draw, &state)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
