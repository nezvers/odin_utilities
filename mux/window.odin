package mux

import "core:mem"
import "core:testing"
import tui "../tui"
import vt_lib "../vt"

WINDOW_PANES_MAX :: 32

// A window: the layout tree and its panes. `panes` is the pane list in tmux's order (what `select-layout` presets and `list-panes` use); a pane's number is
// its `id`, the one the layout holds.
Window :: struct {
    layout: Layout,
    layout_cells: [2 * WINDOW_PANES_MAX + 2]LayoutCell,
    panes: [WINDOW_PANES_MAX]^Pane,
    count: int,
    active: int,                                         // index in `panes`
    next_id: int,
    history_lines: int,
    allocator: mem.Allocator,
    command: []string,                                   // what a new pane runs (empty: the shell)
}

// A window of one pane that fills `columns` x `rows`. The window must stay where it is (the layout points into it).
WindowInit :: proc(w: ^Window, columns: int, rows: int, command: []string, history_lines: int, allocator: mem.Allocator) -> bool {
    w^ = {history_lines = history_lines, allocator = allocator, command = command}
    pane: ^Pane = new(Pane, allocator)
    if !PaneOpen(pane, 0, command, columns, rows, history_lines, allocator) {
        free(pane, allocator)
        return false
    }
    w.panes[0], w.count, w.next_id = pane, 1, 1
    LayoutInit(&w.layout, w.layout_cells[:], columns, rows, 0)
    return true
}

WindowActive :: proc(w: ^Window) -> ^Pane {
    return w.panes[w.active] if w.count > 0 else nil
}

// Where a pane is on the window's screen.
WindowRect :: proc(w: ^Window, p: ^Pane) -> tui.Rect {
    x, y, sx, sy, _ := LayoutPaneRect(&w.layout, p.id)
    return {x, y, sx, sy}
}

WindowIndexOfId :: proc(w: ^Window, id: int) -> int {
    for i in 0 ..< w.count {
        if w.panes[i].id == id {
            return i
        }
    }
    return 0
}

// The panes take the sizes the layout gave them.
WindowFit :: proc(w: ^Window) {
    for i in 0 ..< w.count {
        r: tui.Rect = WindowRect(w, w.panes[i])
        PaneResize(w.panes[i], max(r.width, 1), max(r.height, 1))
    }
}

// Splits the active pane (`.LEFT_RIGHT`: the new one is on the right, `.TOP_BOTTOM`: below) and starts the program in the new pane, which becomes the active one.
WindowSplit :: proc(w: ^Window, kind: LayoutKind) -> bool {
    return WindowSplitWith(w, kind, -1, false, false)
}

// `size` is the wanted size of the new pane (-1: half), `before` puts it left or above, `full` splits the whole window (tmux's `split-window -l -b -f`).
WindowSplitWith :: proc(w: ^Window, kind: LayoutKind, size: int, before: bool, full: bool) -> bool {
    if w.count >= WINDOW_PANES_MAX {
        return false
    }
    active: ^Pane = WindowActive(w)
    id: int = w.next_id
    if !LayoutSplit(&w.layout, active.id, kind, id, size, before, full) {
        return false
    }
    r: tui.Rect = {}
    r.x, r.y, r.width, r.height, _ = LayoutPaneRect(&w.layout, id)
    pane: ^Pane = new(Pane, w.allocator)
    if !PaneOpen(pane, id, w.command, max(r.width, 1), max(r.height, 1), w.history_lines, w.allocator) {
        free(pane, w.allocator)
        LayoutClose(&w.layout, id)
        return false
    }
    w.next_id += 1
    // tmux's pane list: the new pane follows the target (precedes it with `before`); a full size split puts it at the end (at the start with `before`)
    at: int = w.active if before else w.active + 1
    if full {
        at = 0 if before else w.count
    }
    copy(w.panes[at + 1:w.count + 1], w.panes[at:w.count])
    w.panes[at] = pane
    w.count += 1
    w.active = at
    WindowFit(w)
    return true
}

// Closes a pane; its space goes to a neighbour. False when it was the last (the window is empty then and the caller ends it).
WindowClosePane :: proc(w: ^Window, index: int) -> bool {
    pane: ^Pane = w.panes[index]
    if w.count == 1 {
        PaneClose(pane)
        free(pane, w.allocator)
        w.count = 0
        return false
    }
    LayoutClose(&w.layout, pane.id)
    PaneClose(pane)
    free(pane, w.allocator)
    copy(w.panes[index:w.count - 1], w.panes[index + 1:w.count])
    w.count -= 1
    w.panes[w.count] = nil
    if w.active > index || w.active >= w.count {
        w.active = max(w.active - 1, 0)
    }
    WindowFit(w)
    return true
}

WindowResize :: proc(w: ^Window, columns: int, rows: int) {
    LayoutResizeWindow(&w.layout, columns, rows)
    WindowFit(w)
}

// Selects the neighbour in a direction (dx, dy one of the four unit steps): of the panes that lie that way and touch the active pane's span, the closest.
WindowSelect :: proc(w: ^Window, dx: int, dy: int) {
    a: tui.Rect = WindowRect(w, WindowActive(w))
    best: int = -1
    best_distance: int = max(int)
    for i in 0 ..< w.count {
        if i == w.active {
            continue
        }
        r: tui.Rect = WindowRect(w, w.panes[i])
        distance: int
        overlap: bool
        switch {
        case dx > 0:
            distance, overlap = r.x - (a.x + a.width), r.y < a.y + a.height && a.y < r.y + r.height
        case dx < 0:
            distance, overlap = a.x - (r.x + r.width), r.y < a.y + a.height && a.y < r.y + r.height
        case dy > 0:
            distance, overlap = r.y - (a.y + a.height), r.x < a.x + a.width && a.x < r.x + r.width
        case:
            distance, overlap = a.y - (r.y + r.height), r.x < a.x + a.width && a.x < r.x + r.width
        }
        if overlap && distance >= 0 && distance < best_distance {
            best, best_distance = i, distance
        }
    }
    if best >= 0 {
        w.active = best
    }
}

// Reads the output of every pane; true when something changed on a screen.
WindowPump :: proc(w: ^Window) -> bool {
    changed: bool
    for i in 0 ..< w.count {
        changed = PanePump(w.panes[i]) || changed
    }
    return changed
}

BORDER_STYLE :: tui.Style{fg = tui.Color{kind = .INDEXED, r = 8}}
BORDER_ACTIVE :: tui.Style{fg = tui.COLOR_GREEN}

// Draws every pane in its place and the borders between them (the active pane's in green); the cursor is the active pane's.
WindowDraw :: proc(w: ^Window, t: ^tui.Tui, origin_x: int, origin_y: int) {
    for i in 0 ..< w.count {
        pane: ^Pane = w.panes[i]
        r: tui.Rect = WindowRect(w, pane)
        r.x += origin_x
        r.y += origin_y
        vt_lib.VtDraw(&pane.vt, t, r, 0, i == w.active)
    }
    // a pane owns the border to its right and the one below it; the active pane's wins where borders meet
    for pass in 0 ..< 2 {
        for i in 0 ..< w.count {
            if (i == w.active) != (pass == 1) {
                continue
            }
            r: tui.Rect = WindowRect(w, w.panes[i])
            style: tui.Style = BORDER_ACTIVE if i == w.active else BORDER_STYLE
            if r.x + r.width < w.layout.sx {
                for y in 0 ..< r.height {
                    tui.TuiPut(t, origin_x + r.x + r.width, origin_y + r.y + y, '│', style)
                }
            }
            if r.y + r.height < w.layout.sy {
                for x in 0 ..< r.width {
                    tui.TuiPut(t, origin_x + r.x + x, origin_y + r.y + r.height, '─', style)
                }
            }
        }
    }
    // the crossings
    for i in 0 ..< w.count {
        r: tui.Rect = WindowRect(w, w.panes[i])
        if r.x + r.width < w.layout.sx && r.y + r.height < w.layout.sy {
            tui.TuiPut(t, origin_x + r.x + r.width, origin_y + r.y + r.height, '┼', BORDER_STYLE)
        }
    }
}

// Closes every pane.
WindowDestroy :: proc(w: ^Window) {
    for w.count > 0 {
        WindowClosePane(w, w.count - 1)
    }
}

@(test)
WindowTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    w: Window
    testing.expect(t, WindowInit(&w, 80, 24, command, 50, context.allocator))
    testing.expect(t, WindowSplit(&w, .LEFT_RIGHT))
    testing.expect(t, WindowSplit(&w, .TOP_BOTTOM))
    testing.expect_value(t, w.count, 3)
    testing.expect_value(t, w.active, 2)
    testing.expect_value(t, LayoutDump(&w.layout), "d67e,80x24,0,0{40x24,0,0,0,39x24,41,0[39x12,41,0,1,39x11,41,13,2]}")
    for i in 0 ..< w.count {                             // every pane got the size its cell has
        r: tui.Rect = WindowRect(&w, w.panes[i])
        testing.expect_value(t, w.panes[i].vt.columns, r.width)
        testing.expect_value(t, w.panes[i].vt.rows, r.height)
    }
    WindowSelect(&w, -1, 0)
    testing.expect_value(t, w.active, 0)
    WindowSelect(&w, 1, 0)
    testing.expect(t, w.active == 1 || w.active == 2)
    WindowSelect(&w, 0, 1)
    testing.expect_value(t, w.active, 2)
    testing.expect(t, WindowClosePane(&w, 2))
    testing.expect_value(t, LayoutCount(&w.layout), 2)
    WindowResize(&w, 60, 20)
    testing.expect_value(t, w.panes[0].vt.rows, 20)
    WindowDestroy(&w)
    testing.expect_value(t, w.count, 0)
}
