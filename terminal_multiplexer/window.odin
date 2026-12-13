package mux

import "core:strings"
import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"
import pty_lib "../pseudo_terminal"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

WINDOW_PANES_MAX :: 32

// A window: the layout tree and its panes. `panes` is the pane list in tmux's order (what `select-layout` presets and `list-panes` use); a pane's number is
// its `id`, the one the layout holds.
Window :: struct {
    layout: Layout,
    layout_cells: [2 * WINDOW_PANES_MAX + 2]LayoutCell,
    panes: [WINDOW_PANES_MAX]^Pane,
    count: int,
    active: int,                                         // index in `panes`
    last: [WINDOW_PANES_MAX]int,                         // ids of the panes that were active before, the latest first (tmux's `last_panes`)
    last_count: int,
    points: ^int,                                        // the next `active_point` of a pane that becomes active: tmux's counter is one for the whole server
    own_points: int,
    ids: ^int,                                           // the counter of pane numbers (tmux's %N): shared by the windows of a session
    own_ids: int,                                        // the counter of a window that is on its own
    links: int,                                          // how many sessions have it (`link-window`); its number is each session's own
    id: int,                                             // tmux's @N
    options: Options,                                    // the window options; the parent is the session's set
    name: string,                                        // allocated with `allocator`, "" when it has none
    naming: bool,                                        // `automatic-rename-format` is being expanded: its `#{window_name}` is the program
    history_lines: int,
    allocator: mem.Allocator,
    command: []string,                                   // what a new pane runs (empty: the shell)
    zoomed: bool,                                        // the active pane has the whole window (`resize-pane -Z`); the layout is kept as it was
    alerts: bit_set[AlertKind],                          // the flags (`alerts.odin`)
    last_output: time.Tick,                              // for `monitor-silence`
    silence_seen: bool,
    latest: int,                                         // the client (`ClientView.serial`) that used the window last, for `window-size latest`
    fitted: [2]int,                                      // the size the clients last asked for
}

// A window of one pane that fills `columns` x `rows`. The window must stay where it is (the layout points into it). Pane numbers come from `ids` (the counter
// of the session), or from the window's own counter when it is nil.
WindowInit :: proc(w: ^Window, columns: int, rows: int, command: []string, history_lines: int, allocator: mem.Allocator, ids: ^int = nil, points: ^int = nil, start: PaneStart = {}) -> bool {
    w^ = {history_lines = history_lines, allocator = allocator, command = command, ids = ids, points = points}
    if w.ids == nil {
        w.ids = &w.own_ids
    }
    if w.points == nil {
        w.points = &w.own_points
    }
    first: int = w.ids^
    pane: ^Pane = new(Pane, allocator)
    if !PaneOpen(pane, first, command, columns, rows, history_lines, allocator, start) {
        free(pane, allocator)
        return false
    }
    w.ids^ += 1
    w.panes[0], w.count = pane, 1
    pane.active_point = w.points^                        // the first pane of a window became active when it was made
    w.points^ += 1
    LayoutInit(&w.layout, w.layout_cells[:], columns, rows, first)
    return true
}

// The options of a pane, over those of the window it is in now (a pane may have moved since the last time).
PaneOptions :: proc(w: ^Window, p: ^Pane) -> ^Options {
    p.options.parent = &w.options
    return &p.options
}

WindowActive :: proc(w: ^Window) -> ^Pane {
    return w.panes[w.active] if w.count > 0 else nil
}

// Where a pane is on the window's screen. The others keep their places while one is zoomed, though they are not shown.
WindowRect :: proc(w: ^Window, p: ^Pane) -> tui.Rect {
    if w.zoomed && p == w.panes[w.active] {
        root: LayoutCell = w.layout.cells[w.layout.root]
        return {0, 1 if w.layout.status == 1 else 0, root.sx, max(root.sy - (1 if w.layout.status != 0 else 0), 0)}
    }
    return LayoutRect(w, p)
}

// Gives the active pane the whole window (a window of one pane has it already).
WindowZoom :: proc(w: ^Window) {
    if !w.zoomed && w.count > 1 {
        w.zoomed = true
        WindowFit(w)
    }
}

WindowUnzoom :: proc(w: ^Window) {
    if w.zoomed {
        w.zoomed = false
        WindowFit(w)
    }
}

// The layout string of what is shown (tmux's `window_visible_layout`), temp memory.
WindowVisibleLayout :: proc(w: ^Window) -> string {
    if !w.zoomed {
        return LayoutDump(&w.layout)
    }
    cells: []LayoutCell = make([]LayoutCell, 4, context.temp_allocator)
    shown: Layout
    LayoutInit(&shown, cells, w.layout.cells[w.layout.root].sx, w.layout.cells[w.layout.root].sy, w.panes[w.active].id)
    return LayoutDump(&shown)
}

// The place of a pane in the layout, zoomed or not: what the direction search and the borders go by.
@(private)
LayoutRect :: proc(w: ^Window, p: ^Pane) -> tui.Rect {
    x, y, sx, sy, _ := LayoutPaneRect(&w.layout, p.id)
    if index := LayoutFind(&w.layout, p.id); index != NONE && LayoutHasStatus(&w.layout, index) {
        y += 1 if w.layout.status == 1 else 0
        sy = max(sy - 1, 0)
    }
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
    w.layout.status = OptionNumber(&w.options, "pane-border-status")
    for i in 0 ..< w.count {
        r: tui.Rect = WindowRect(w, w.panes[i])
        PaneResize(w.panes[i], max(r.width, 1), max(r.height, 1))
    }
}

// Splits the active pane (`.LEFT_RIGHT`: the new one is on the right, `.TOP_BOTTOM`: below) and starts the program in the new pane, which becomes the active one.
WindowSplit :: proc(w: ^Window, kind: LayoutKind) -> bool {
    return WindowSplitWith(w, w.active, kind, -1, false, false, true)
}

// Splits the pane at `target`. `size` is the wanted size of the new pane (-1: half), `before` puts it left or above, `full` splits the whole window (tmux's
// `split-window -l -b -f`), `focus` makes the new pane the active one (no `-d`).
WindowSplitWith :: proc(w: ^Window, target: int, kind: LayoutKind, size: int, before: bool, full: bool, focus: bool, start: PaneStart = {}, failed_to_start: ^bool = nil) -> bool {
    if w.count >= WINDOW_PANES_MAX {
        return false
    }
    WindowUnzoom(w)
    id: int = w.ids^
    if !LayoutSplit(&w.layout, w.panes[target].id, kind, id, size, before, full) {
        return false
    }
    r: tui.Rect = {}
    r.x, r.y, r.width, r.height, _ = LayoutPaneRect(&w.layout, id)
    pane: ^Pane = new(Pane, w.allocator)
    start := start
    PaneDefaults(&start, &w.options)
    if !PaneOpen(pane, id, w.command, max(r.width, 1), max(r.height, 1), w.history_lines, w.allocator, start) {
        free(pane, w.allocator)
        LayoutClose(&w.layout, id)
        if failed_to_start != nil {
            failed_to_start^ = true
        }
        return false
    }
    w.ids^ += 1
    // tmux's pane list: the new pane follows the target (precedes it with `before`); a full size split puts it at the end (at the start with `before`)
    at: int = target if before else target + 1
    if full {
        at = 0 if before else w.count
    }
    active_id: int = w.panes[w.active].id
    copy(w.panes[at + 1:w.count + 1], w.panes[at:w.count])
    w.panes[at] = pane
    w.count += 1
    w.active = WindowIndexOfId(w, active_id)
    if focus {
        WindowSetActive(w, at)
    }
    WindowFit(w)
    return true
}

// Makes the pane at `index` the active one (tmux's `window_set_active_pane`): the one that was active goes on top of the stack of last panes, and the new
// one counts as the most recently used for the direction search.
WindowSetActive :: proc(w: ^Window, index: int) {
    if index == w.active {
        return
    }
    zoomed: bool = w.zoomed
    old: int = w.panes[w.active].id
    WindowLastRemove(w, w.panes[index].id)
    WindowLastRemove(w, old)
    copy(w.last[1:w.last_count + 1], w.last[:w.last_count])
    w.last[0] = old
    w.last_count += 1
    w.active = index
    w.panes[index].active_point = w.points^
    w.points^ += 1
    if zoomed {
        WindowUnzoom(w)                                  // another pane ends the zoom (`select-pane -Z` zooms it again)
    }
}

@(private)
WindowLastRemove :: proc(w: ^Window, id: int) {
    for i in 0 ..< w.last_count {
        if w.last[i] == id {
            copy(w.last[i:w.last_count - 1], w.last[i + 1:w.last_count])
            w.last_count -= 1
            return
        }
    }
}

// Closes a pane; its space goes to a neighbour. False when it was the last (the window is empty then and the caller ends it). When the pane was the
// active one, the pane that was active before takes over, else the previous one in the list, else the next (tmux's `window_lost_pane`).
WindowClosePane :: proc(w: ^Window, index: int) -> bool {
    pane: ^Pane = w.panes[index]
    if w.count == 1 {
        PaneClose(pane)
        free(pane, w.allocator)
        w.count = 0
        return false
    }
    WindowDetachPane(w, index)
    PaneClose(pane)
    free(pane, w.allocator)
    return true
}

// Takes a pane out of a window that has others, as closing does, and leaves it open: the caller gives it another place.
WindowDetachPane :: proc(w: ^Window, index: int) {
    pane: ^Pane = w.panes[index]
    w.zoomed = false
    LayoutClose(&w.layout, pane.id)
    WindowLastRemove(w, pane.id)
    active_id: int = w.panes[w.active].id
    if index == w.active {
        switch {
        case w.last_count > 0:
            active_id = w.last[0]
            WindowLastRemove(w, active_id)
        case index > 0:
            active_id = w.panes[index - 1].id
        case:
            active_id = w.panes[index + 1].id
        }
    }
    copy(w.panes[index:w.count - 1], w.panes[index + 1:w.count])
    w.count -= 1
    w.panes[w.count] = nil
    w.active = WindowIndexOfId(w, active_id)
    WindowFit(w)
}

WindowResize :: proc(w: ^Window, columns: int, rows: int) {
    LayoutResizeWindow(&w.layout, columns, rows)
    WindowFit(w)
}

// The pane next to the one at `index` in a direction, as tmux finds it (`window_pane_find_up/down/left/right`): the panes whose edge touches this pane's
// edge (one cell of border between) and overlap its span; past the window's edge the search wraps to the opposite edge; of several the most recently
// active wins. -1 when there is none. (dx, dy) is one of (0, -1), (0, 1), (-1, 0), (1, 0).
WindowPaneFind :: proc(w: ^Window, index: int, dx: int, dy: int) -> int {
    a: tui.Rect = LayoutRect(w, w.panes[index])
    // the window is as big as its tree: tmux gives the window the size the layout ended up with when a size was too small for its panes
    columns, rows: int = w.layout.cells[w.layout.root].sx, w.layout.cells[w.layout.root].sy
    edge: int
    switch {
    case dy < 0:
        switch w.layout.status {
        case 1: edge = a.y if a.y != 1 else rows + 1
        case 2: edge = a.y if a.y != 0 else rows
        case: edge = a.y if a.y != 0 else rows + 1
        }
    case dy > 0:
        edge = a.y + a.height + 1
        if edge >= (rows - 1 if w.layout.status == 2 else rows) {
            edge = 1 if w.layout.status == 1 else 0
        }
    case dx < 0:
        edge = a.x if a.x != 0 else columns + 1
    case:
        edge = a.x + a.width + 1
        if edge >= columns {
            edge = 0
        }
    }
    // the span of this pane across the border: columns for up and down, rows for left and right
    first, last: int = a.y, a.y + a.height
    if dy != 0 {
        first, last = a.x, a.x + a.width
    }
    best: int = -1
    for i in 0 ..< w.count {
        if i == index {
            continue
        }
        r: tui.Rect = LayoutRect(w, w.panes[i])
        touches: bool
        start, end: int
        switch {
        case dy < 0:
            touches, start, end = r.y + r.height + 1 == edge, r.x, r.x + r.width - 1
        case dy > 0:
            touches, start, end = r.y == edge, r.x, r.x + r.width - 1
        case dx < 0:
            touches, start, end = r.x + r.width + 1 == edge, r.y, r.y + r.height - 1
        case:
            touches, start, end = r.x == edge, r.y, r.y + r.height - 1
        }
        if !touches {
            continue
        }
        if !((start < first && end > last) || (start >= first && start <= last) || (end >= first && end <= last)) {
            continue
        }
        if best < 0 || w.panes[i].active_point > w.panes[best].active_point {
            best = i
        }
    }
    return best
}

// Makes the neighbour in a direction the active pane (nothing when there is none).
WindowSelect :: proc(w: ^Window, dx: int, dy: int) {
    if found := WindowPaneFind(w, w.active, dx, dy); found >= 0 {
        WindowSetActive(w, found)
    }
}

// Reads the output of every pane; true when something changed on a screen.
WindowPump :: proc(w: ^Window) -> bool {
    changed: bool
    for i in 0 ..< w.count {
        pane: ^Pane = w.panes[i]
        options: ^Options = PaneOptions(w, pane)
        pane.vt.title_locked = OptionNumber(options, "allow-set-title") == 0
        pane.vt.scroll_on_clear = OptionNumber(options, "scroll-on-clear") != 0
        pane.vt.no_alternate = OptionNumber(options, "alternate-screen") == 0
        if OptionNumber(options, "allow-passthrough") == 0 {
            pane.vt.passthrough = nil
        } else {
            if pane.passthrough == nil {
                pane.passthrough = make([]byte, PANE_PASSTHROUGH, pane.allocator)
            }
            pane.vt.passthrough = pane.passthrough
        }
        changed = PanePump(pane) || changed
        if pane.rename_seen != pane.vt.rename_version {
            pane.rename_seen = pane.vt.rename_version    // one that came while it was not allowed stays ignored
            if OptionNumber(options, "allow-rename") != 0 {
                WindowProgramRename(w, vt_lib.VtRename(&pane.vt))
            }
        }
    }
    return changed
}

// `ESC k name ST` of a program in the window (`allow-rename`): the name is kept as after `rename-window`; an empty one gives the automatic name back.
@(private)
WindowProgramRename :: proc(w: ^Window, name: string) {
    if name != "" {
        WindowRename(w, name)
        return
    }
    OptionUnset(&w.options, "automatic-rename")
    delete(w.name, w.allocator)
    w.name = ""
}

// Draws every pane in its place and the borders between them (`pane-border-style`, around the active one `pane-active-border-style`); the cursor is the
// active pane's.
WindowDraw :: proc(s: ^Session, w: ^Window, t: ^tui.Tui, origin_x: int, origin_y: int) {
    for i in 0 ..< w.count {
        pane: ^Pane = w.panes[i]
        if w.zoomed && i != w.active {
            continue
        }
        r: tui.Rect = WindowRect(w, pane)
        r.x += origin_x
        r.y += origin_y
        if r.height <= 0 {
            continue                                     // the status line of a pane that is one row high
        }
        if pane.clock {
            ClockDraw(w, t, r)
        } else if pane.copy != nil {
            keys, _ := OptionShow(&w.options, "mode-keys")
            CopyDraw(pane, t, r, CopyStylesOf(&w.options, {s, w, i}), {s, w, i}, keys == "vi", i == w.active)
        } else {
            vt_lib.VtDraw(&pane.vt, t, r, 0, i == w.active)
        }
        PaneColoursDraw(s, w, i, t, r)
    }
    if w.zoomed && w.layout.status == 0 {
        return
    }
    ctx: FormatContext = {s, w, -1}
    plain: tui.Style = StyleOption(&w.options, ctx, "pane-border-style", {})
    active: tui.Style = StyleOption(&w.options, ctx, "pane-active-border-style", {})
    BordersDraw(s, w, t, origin_x, origin_y, plain, active)
}

// The default colours of a pane are those of `window-style`, in the active one those of `window-active-style` where that has them (tmux's
// `tty_default_colours`).
@(private)
PaneColoursDraw :: proc(s: ^Session, w: ^Window, index: int, t: ^tui.Tui, r: tui.Rect) {
    ctx: FormatContext = {s, w, index}
    options: ^Options = PaneOptions(w, w.panes[index])
    style: tui.Style = StyleOption(options, ctx, "window-style", {})
    if index == w.active {
        active: tui.Style = StyleOption(options, ctx, "window-active-style", {})
        style.fg = active.fg if active.fg != tui.COLOR_DEFAULT else style.fg
        style.bg = active.bg if active.bg != tui.COLOR_DEFAULT else style.bg
    }
    if style.fg != tui.COLOR_DEFAULT || style.bg != tui.COLOR_DEFAULT {
        tui.TuiDefaultColors(t, r, style.fg, style.bg)
    }
}

// The panes what is typed into `target` goes to: itself, and with `synchronize-panes` every other one of the window that shows and is not reading the keys itself
// (tmux's `window_pane_copy_key`).
@(private)
WindowTyped :: proc(w: ^Window, target: ^Pane) -> []^Pane {
    list: [dynamic]^Pane = make([dynamic]^Pane, context.temp_allocator)
    append(&list, target)
    if OptionNumber(PaneOptions(w, target), "synchronize-panes") != 0 && !w.zoomed {
        for pane in w.panes[:w.count] {
            if pane != target && pane.copy == nil && !pane.clock && OptionNumber(PaneOptions(w, pane), "synchronize-panes") != 0 {
                append(&list, pane)
            }
        }
    }
    return list[:]
}

WindowKey :: proc(w: ^Window, target: ^Pane, key: tui.Key) {
    for pane in WindowTyped(w, target) {
        PaneKey(pane, key)
    }
}

WindowPaste :: proc(w: ^Window, target: ^Pane, text: string) {
    for pane in WindowTyped(w, target) {
        PanePaste(pane, text)
    }
}

// Bytes as they are (`send-keys -l`).
WindowWrite :: proc(w: ^Window, target: ^Pane, text: string) {
    for pane in WindowTyped(w, target) {
        if pane.active && !pane.exited {
            pty_lib.PtyWrite(&pane.pty, transmute([]byte)text)
        }
    }
}

// With `automatic-rename` off a window keeps the name it has, with it on the name follows the program of its active pane again.
@(private)
WindowNameSync :: proc(w: ^Window) {
    if OptionNumber(&w.options, "automatic-rename") != 0 {
        delete(w.name, w.allocator)
        w.name = ""
    } else if w.name == "" && w.count > 0 {
        w.name = strings.clone(WindowName(w), w.allocator)       // the automatic name it has now stays
    }
}

// A name given to a window is kept: `automatic-rename` goes off for it (tmux's `rename-window` and `new-window -n`).
@(private)
WindowRename :: proc(w: ^Window, name: string) {
    delete(w.name, w.allocator)
    w.name = strings.clone(name, w.allocator)
    OptionSet(&w.options, "automatic-rename", "off")
}

// Closes every pane.
WindowDestroy :: proc(w: ^Window) {
    for w.count > 0 {
        WindowClosePane(w, w.count - 1)
    }
    delete(w.name, w.allocator)
    w.name = ""
}

// The strings are what tmux 3.6 gives for the same panes.
@(test)
WindowZoomTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command = command
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 80 -y 24"), c.message)
    c.home = sv.sessions[0]
    w: ^Window = c.home.current
    testing.expect(t, CommandRunText(&c, "resize-pane -Z"), c.message)
    testing.expect(t, !w.zoomed)                         // one pane has the window already
    testing.expect(t, CommandRunText(&c, "split-window -h; resize-pane -Z"), c.message)
    testing.expect(t, w.zoomed)
    testing.expect_value(t, w.panes[1].vt.columns, 80)
    testing.expect_value(t, w.panes[0].vt.columns, 40)
    testing.expect_value(t, WindowFlags({c.home, w, -1}), "*Z")
    testing.expect_value(t, WindowVisibleLayout(w)[5:], "80x24,0,0,1")

    // `-Z` keeps the zoom on the pane moved to, without it the zoom ends
    testing.expect(t, CommandRunText(&c, "select-pane -L -Z"), c.message)
    testing.expect(t, w.zoomed && w.active == 0)
    testing.expect_value(t, w.panes[0].vt.columns, 80)
    testing.expect_value(t, w.panes[1].vt.columns, 39)
    testing.expect(t, CommandRunText(&c, "select-pane -R"), c.message)
    testing.expect(t, !w.zoomed && w.active == 1)
    testing.expect_value(t, w.panes[0].vt.columns, 40)

    // a split and a closed pane end it
    testing.expect(t, CommandRunText(&c, "resize-pane -Z; split-window"), c.message)
    testing.expect(t, !w.zoomed)
    testing.expect(t, CommandRunText(&c, "split-window -Z"), c.message)
    testing.expect(t, w.zoomed && w.count == 4)
    // a split that has no room leaves the window unzoomed
    testing.expect(t, !CommandRunText(&c, "split-window -l 999 -Z; split-window -h -l 999 -Z; split-window -Z; split-window -Z; split-window -Z; split-window -Z"))
    testing.expect(t, !w.zoomed)
    testing.expect(t, CommandRunText(&c, "resize-pane -Z"), c.message)
    testing.expect(t, CommandRunText(&c, "kill-pane"), c.message)
    testing.expect(t, !w.zoomed)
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
    testing.expect_value(t, w.active, 1)                 // below the bottom pane is the top of the window: the search wraps
    testing.expect(t, WindowClosePane(&w, 2))
    testing.expect_value(t, LayoutCount(&w.layout), 2)
    WindowResize(&w, 60, 20)
    testing.expect_value(t, w.panes[0].vt.rows, 20)
    WindowDestroy(&w)
    testing.expect_value(t, w.count, 0)
}

// The name of a window that was not given one follows `automatic-rename-format`.
@(test)
AutomaticNameTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"sleep", "30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 40 -y 10 -s work"), c.message)
    s: ^Session = sv.sessions[0]
    c.session, c.home, c.window = s, s, s.current
    w: ^Window = s.current
    program: string = WindowActive(w).name
    testing.expect_value(t, WindowName(w), program)
    testing.expect(t, CommandRunText(&c, "copy-mode"), c.message)
    testing.expect_value(t, WindowName(w), "[tmux]")
    testing.expect(t, CommandRunText(&c, "send-keys -X cancel"), c.message)
    testing.expect(t, CommandRunText(&c, "set -g automatic-rename-format '<#{pane_current_command}:#{window_panes}>'"), c.message)
    testing.expect_value(t, WindowName(w), fmt.tprintf("<%s:1>", program))
    // a format that asks for the name it is making
    testing.expect(t, CommandRunText(&c, "set -g automatic-rename-format '#{window_name}!'"), c.message)
    testing.expect_value(t, WindowName(w), fmt.tprintf("%s!", program))
    // turned off, the window keeps what it is called
    testing.expect(t, CommandRunText(&c, "set -w automatic-rename off"), c.message)
    testing.expect(t, CommandRunText(&c, "set -g automatic-rename-format other"), c.message)
    testing.expect_value(t, WindowName(w), fmt.tprintf("%s!", program))
}
