package mux

import "core:testing"
import "core:unicode/utf8"
import vt_lib "../virtual_terminal"
import tui "../terminal_ui"

// How large a window is when clients of different sizes look at it (`window-size`, `aggressive-resize`), after `resize.c` of tmux 3.6, and what a client sees of
// a window that is larger or smaller than its terminal (`tty_window_offset`, `CELL_OUTSIDE`).
// Not here: panning by hand (`refresh-client -U` and the others).

WindowSizeMode :: enum u8 {                              // the order of the choices of `window-size`
    LARGEST, SMALLEST, MANUAL, LATEST,
}

// The terminal of an attached client, by its slot in `Server.client_homes`.
ClientView :: struct {
    serial: int,                                         // which client it is, never given again; 0: none
    columns, rows: int,
}

WindowSizeOf :: proc(options: ^Options) -> WindowSizeMode {
    return WindowSizeMode(clamp(OptionNumber(options, "window-size"), 0, int(max(WindowSizeMode))))
}

// Whether a client of session `home` has a say for window `w` of session `s`: its own session, or one the window is linked into.
@(private)
ClientHas :: proc(home: ^Session, s: ^Session, w: ^Window) -> bool {
    return home == s || (home != nil && w != nil && w.links > 1 && WindowNumber(home, w) >= 0)
}

// The size the clients of session `s` give window `w` (nil: a window that is about to be made). False when none has a say, the size is kept then.
// `latest` counts one client alone, of several the one that used the window last.
ClientsSize :: proc(sv: ^Server, s: ^Session, w: ^Window, mode: WindowSizeMode, aggressive: bool) -> (columns: int, rows: int, ok: bool) {
    seen: int
    for home, slot in sv.client_homes {
        if ClientHas(home, s, w) && sv.client_views[slot].serial != 0 {
            seen += 1
        }
    }
    if aggressive && w != nil && w != s.current {
        looked: bool
        for other in sv.sessions[:sv.count] {
            looked = looked || (w.links > 1 && other.current == w)
        }
        if !looked {
            return                                       // nobody looks at it
        }
    }
    latest: int = w.latest if w != nil else (s.current.latest if s.current != nil else 0)
    for home, slot in sv.client_homes {
        view: ClientView = sv.client_views[slot]
        if !ClientHas(home, s, w) || view.serial == 0 || (mode == .LATEST && seen > 1 && view.serial != latest) {
            continue
        }
        x, y: int = view.columns, max(view.rows - StatusRows(home), 1)
        switch {
        case !ok:
            columns, rows = x, y
        case mode == .LARGEST:
            columns, rows = max(columns, x), max(rows, y)
        case:
            columns, rows = min(columns, x), min(rows, y)
        }
        ok = true
    }
    return
}

// Gives every window the size its clients ask for. True when one changed. `c` is for the hooks of the change.
ServerFit :: proc(c: ^CommandContext) -> (changed: bool) {
    sv: ^Server = c.server
    for s in sv.sessions[:sv.count] {
        for w in s.windows[:s.count] {
            if w.links > 1 && WindowHolder(sv, w) != s {
                continue
            }
            mode: WindowSizeMode = WindowSizeOf(&w.options)
            if mode == .MANUAL {
                w.fitted = {}
                continue
            }
            columns, rows, ok := ClientsSize(sv, s, w, mode, OptionNumber(&w.options, "aggressive-resize") != 0)
            // what was asked for is kept: a tree that cannot be that small stays larger
            if !ok || w.fitted == {columns, rows} {
                continue
            }
            w.fitted = {columns, rows}
            if w.layout.sx == columns && w.layout.sy == rows {
                continue
            }
            if !changed {
                HooksEnter(c)
                changed = true
            }
            WindowResize(w, columns, rows)
        }
        // the size of the next window
        if columns, rows, ok := ClientsSize(sv, s, nil, WindowSizeOf(&s.current.options), false); ok {
            s.columns, s.rows = columns, rows
        }
    }
    if changed {
        HooksLeave(c)
    }
    return
}

// The first cell of window `w` that a screen shows which has `columns` x `rows` for it: a larger window is moved so that the cursor can be seen.
WindowOffset :: proc(w: ^Window, columns: int, rows: int) -> (x: int, y: int) {
    sx, sy: int = w.layout.sx, w.layout.sy
    if (columns >= sx && rows >= sy) || columns <= 0 || rows <= 0 {
        return
    }
    p: ^Pane = WindowActive(w)
    if p == nil {
        return
    }
    r: tui.Rect = WindowRect(w, p)
    cursor_x, cursor_y: int
    switch {
    case p.copy != nil:
        cursor_x, cursor_y = p.copy.x, p.copy.y - p.copy.top
    case .CURSOR_VISIBLE in vt_lib.VtModes(&p.vt):
        cursor_x, cursor_y = p.vt.cursor.x, p.vt.cursor.y
    case:
        return
    }
    Along :: proc(cursor: int, shown: int, size: int) -> int {
        switch {
        case cursor < shown: return 0
        case cursor > size - shown: return size - shown
        }
        return cursor - shown / 2
    }
    return max(Along(r.x + cursor_x, columns, sx), 0), max(Along(r.y + cursor_y, rows, sy), 0)
}

// What a screen shows beside a window that is smaller than it: the line along the window's right and bottom edge, and `fill-character` (else a dot) beyond. `area`
// is what the screen has for the window, (origin_x, origin_y) the window's first cell.
OutsideDraw :: proc(s: ^Session, w: ^Window, t: ^tui.Tui, origin_x: int, origin_y: int, area: tui.Rect) {
    sx, sy: int = w.layout.sx, w.layout.sy
    if origin_x + sx >= area.x + area.width && origin_y + sy >= area.y + area.height {
        return
    }
    style: tui.Style = StyleOption(&w.options, {s, w, -1}, "pane-border-style", {})
    fill: rune
    if text := OptionText(&w.options, "fill-character"); text != "" {
        fill, _ = utf8.decode_rune_in_string(text)
    }
    for y in area.y ..< area.y + area.height {
        for x in area.x ..< area.x + area.width {
            wx, wy: int = x - origin_x, y - origin_y
            if wx < sx && wy < sy {
                continue
            }
            glyph, outside := BorderOutside(w, wx, wy)
            if fill != 0 && outside {
                glyph = fill
            }
            tui.TuiPut(t, x, y, glyph, style)
        }
    }
}

// Two clients of one session, after tmux 3.6.
@(test)
WindowSizeTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 80 -y 24 -s a"), c.message)
    testing.expect(t, CommandRunText(&c, "new-window -d"), c.message)
    s: ^Session = sv.sessions[0]
    first, second: ^Window = s.windows[0], s.windows[1]
    Size :: proc(w: ^Window) -> [2]int {
        return {w.layout.sx, w.layout.sy}
    }
    fit: CommandContext = {server = &sv}
    // nobody attached: the size stays
    testing.expect(t, !ServerFit(&fit))
    sv.client_homes[1], sv.client_views[1] = s, {1, 100, 30}
    ServerFit(&fit)
    testing.expect_value(t, Size(first), [2]int{100, 29})
    testing.expect_value(t, Size(second), [2]int{100, 29})
    // `latest`: with two clients the one that used the window, a window none used keeps its size
    sv.client_homes[2], sv.client_views[2] = s, {2, 60, 20}
    ServerFit(&fit)
    testing.expect_value(t, Size(first), [2]int{100, 29})
    first.latest = 2
    ServerFit(&fit)
    testing.expect_value(t, Size(first), [2]int{60, 19})
    testing.expect_value(t, Size(second), [2]int{100, 29})
    testing.expect(t, !ServerFit(&fit))
    testing.expect(t, CommandRunText(&c, "set -g window-size smallest"), c.message)
    ServerFit(&fit)
    testing.expect_value(t, Size(second), [2]int{60, 19})
    testing.expect(t, CommandRunText(&c, "set -g window-size largest"), c.message)
    ServerFit(&fit)
    testing.expect_value(t, Size(first), [2]int{100, 29})
    // `aggressive-resize` leaves the windows nobody looks at
    testing.expect(t, CommandRunText(&c, "set -g aggressive-resize on ; set -g window-size smallest"), c.message)
    ServerFit(&fit)
    testing.expect_value(t, Size(first), [2]int{60, 19})
    testing.expect_value(t, Size(second), [2]int{100, 29})
    // `resize-window` makes the window `manual`: the clients leave it alone until the option is unset
    testing.expect(t, CommandRunText(&c, "resize-window -t a:0 -x 70 -y 10"), c.message)
    ServerFit(&fit)
    testing.expect_value(t, Size(first), [2]int{70, 10})
    testing.expect(t, CommandRunText(&c, "resize-window -t a:0 -R 5 ; resize-window -t a:0 -U 2"), c.message)
    testing.expect_value(t, Size(first), [2]int{75, 8})
    testing.expect(t, CommandRunText(&c, "resize-window -t a:0 -A"), c.message)
    testing.expect_value(t, Size(first), [2]int{100, 29})
    testing.expect(t, CommandRunText(&c, "set -w -u -t a:0 window-size"), c.message)
    ServerFit(&fit)
    testing.expect_value(t, Size(first), [2]int{60, 19})
    // a session's name alone is a target for panes and windows
    testing.expect(t, CommandRunText(&c, "new-session -d -s other ; send-keys -t a x ; select-pane -t other ; rename-window -t a named"), c.message)
    testing.expect_value(t, s.current.name, "named")
    // a larger window is moved to the cursor, a smaller one has its edge drawn
    x, y := WindowOffset(first, 40, 19)
    testing.expect_value(t, [2]int{x, y}, [2]int{0, 0})
    vt_lib.VtWrite(&first.panes[0].vt, transmute([]byte)string("\e[15;55H"))
    x, y = WindowOffset(first, 40, 10)
    testing.expect_value(t, [2]int{x, y}, [2]int{20, 9})
    vt_lib.VtWrite(&first.panes[0].vt, transmute([]byte)string("\e[7;45H"))
    x, y = WindowOffset(first, 40, 10)
    testing.expect_value(t, [2]int{x, y}, [2]int{20, 0})
}
