package mux

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import pty_lib "pseudo_terminal"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

// What the mouse does with `set -g mouse on`: what tmux's default mouse bindings do (`key-bindings.c`). A click selects a pane or a window of the status line,
// a drag moves a border or selects text and copies it, the wheel looks back, two or three clicks copy a word or a line, and a program that asked for the mouse
// gets it instead. The bindings themselves cannot be changed (there are no mouse key names).

MOUSE_DOUBLE_CLICK :: 500 * time.Millisecond             // a press this soon after one on the same cell is its second
MOUSE_SHOW_SELECTION :: 300 * time.Millisecond           // how long a double click's word is seen before it is copied
MOUSE_WHEEL_LINES :: 5

MouseDrag :: enum u8 {
    NONE,
    PENDING,                                             // pressed in a pane: a drag will select
    SELECT,
    BORDER,
    PROGRAM,                                             // the program of the pane has the button
}

MOUSE_BORDERS_MAX :: 5

// A border that is dragged: the one `LayoutMoveBorder` finds from `pane`, kept `offset` cells from the pointer.
MouseBorder :: struct {
    pane, offset: int,
    kind: LayoutKind,
}

MouseState :: struct {
    drag: MouseDrag,
    pane: int,                                           // the id of the pane the button went down on (BORDER: of the first border)
    borders: [MOUSE_BORDERS_MAX]MouseBorder,             // two where borders cross
    border_count: int,
    x, y: int,                                           // where it went down
    last_press: time.Tick,
    last_x, last_y: int,
    clicks: int,
    release_at: time.Tick,                               // when a double or triple click's selection is copied, zero: nothing waits
    release_pane: int,
}

// The pane at a cell of the window, or the pane whose border is there.
@(private)
MouseFind :: proc(w: ^Window, x: int, y: int) -> (index: int, border: bool) {
    if w.zoomed {                                        // only the active pane is there, and it has no borders
        r: tui.Rect = WindowRect(w, w.panes[w.active])
        inside: bool = x < r.width && y < r.height
        return w.active if inside else -1, false
    }
    for i in 0 ..< w.count {
        r: tui.Rect = WindowRect(w, w.panes[i])
        if x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height {
            return i, false
        }
    }
    for i in 0 ..< w.count {
        r: tui.Rect = WindowRect(w, w.panes[i])
        // the border at the side of a pane goes on past its status line (`pane-border-status`), but as in tmux not onto a row on top of the window
        from, to: int = r.y, r.y + r.height
        cell: int = LayoutFind(&w.layout, w.panes[i].id)
        if cell != NONE && LayoutHasStatus(&w.layout, cell) {
            if w.layout.status == 1 && r.y > 1 {
                from -= 1
            } else if w.layout.status == 2 {
                to += 1
            }
        }
        if x == r.x + r.width && y >= from && y < to || y == r.y + r.height && x >= r.x && x < r.x + r.width {
            return i, true
        }
    }
    // where borders cross no pane is beside the cell; as in tmux a row on top of the window is not looked at
    if !(w.layout.status == 1 && y == 0) && LayoutBorderAt(&w.layout, x, y) != NONE {
        return -1, true
    }
    return -1, false
}

// The borders a drag from (x, y) moves: the ones there and in the four cells around it, as tmux's `resize-pane -M`.
@(private)
MouseBordersAt :: proc(l: ^Layout, state: ^MouseState, x: int, y: int) {
    offsets: [MOUSE_BORDERS_MAX][2]int = {{0, 0}, {0, 1}, {1, 0}, {0, -1}, {-1, 0}}
    cells: [MOUSE_BORDERS_MAX]int
    state.border_count = 0
    for offset in offsets {
        index: int = LayoutBorderAt(l, x + offset.x, y + offset.y)
        if index == NONE || slice.contains(cells[:state.border_count], index) {
            continue
        }
        cell: LayoutCell = l.cells[index]
        kind: LayoutKind = l.cells[cell.parent].kind
        position: int = cell.xoff + cell.sx - x if kind == .LEFT_RIGHT else cell.yoff + cell.sy - y
        // from the last pane in the cell `LayoutMoveBorder` comes up to this border
        leaf: int = index
        for l.cells[leaf].kind != .PANE {
            leaf = l.cells[leaf].last
        }
        cells[state.border_count] = index
        state.borders[state.border_count] = {pane = l.cells[leaf].pane, offset = position, kind = kind}
        state.border_count += 1
    }
}

// The window whose name is at column `x` of the status line (`SessionDraw` writes them), nil when none is.
@(private)
StatusWindowAt :: proc(s: ^Session, x: int, columns: int) -> ^Window {
    for part in StatusParts(s, columns) {
        if part.window != nil && x >= part.from && x < part.to {
            return part.window
        }
    }
    return nil
}

@(private)
WantsMouse :: proc(p: ^Pane) -> bool {
    return p.copy == nil && vt_lib.VtModes(&p.vt) & {.MOUSE_CLICK, .MOUSE_DRAG, .MOUSE_ANY} != {}
}

// Does the client's terminal have to report the mouse: the `mouse` option, or else the program it types to asked for it (as tmux, which passes the
// mouse to such a program also with the option off).
ClientWantsMouse :: proc(c: ^CommandContext) -> bool {
    s: ^Session = c.home
    if s == nil {
        return false
    }
    if OptionNumber(&s.options, "mouse") != 0 {
        return true
    }
    if c.popup.pane != nil {
        return WantsMouse(c.popup.pane)
    }
    return s.current.count > 0 && WantsMouse(WindowActive(s.current))
}

// With `mouse` off the multiplexer does nothing of its own with it: a report goes to the active pane, when its program asked and the pointer is on it.
@(private)
MousePassThrough :: proc(c: ^CommandContext, mouse: tui.Mouse) -> bool {
    s: ^Session = c.home
    if c.popup.pane != nil {
        PopupMouse(c, mouse)
        return true
    }
    w: ^Window = s.current
    if w.count == 0 || c.menu.open || c.tree.open || !WantsMouse(WindowActive(w)) {
        return false
    }
    rows: int = c.rows if c.rows > 0 else s.rows + StatusRows(s)
    off_x, off_y := WindowOffset(w, c.columns, rows - StatusRows(s))
    inside := mouse
    inside.x += off_x
    inside.y += off_y - (StatusRows(s) if StatusTop(s) else 0)
    p: ^Pane = WindowActive(w)
    r: tui.Rect = WindowRect(w, p)
    if inside.x >= r.x && inside.x < r.x + r.width && inside.y >= r.y && inside.y < r.y + r.height {
        MouseSend(p, r, inside)
    }
    return false
}

// The report a program gets, in the encoding it asked for: `x` and `y` are cells of its pane.
MouseBytes :: proc(mouse: tui.Mouse, x: int, y: int, sgr: bool, buffer: []byte) -> []byte {
    code: int
    switch mouse.button {
    case .LEFT:
        code = 0
    case .MIDDLE:
        code = 1
    case .RIGHT:
        code = 2
    case .NONE:
        code = 3
    }
    #partial switch mouse.kind {
    case .WHEEL_UP:
        code = 64
    case .WHEEL_DOWN:
        code = 65
    case .WHEEL_LEFT:
        code = 66
    case .WHEEL_RIGHT:
        code = 67
    case .DRAG, .MOVE:
        code += 32
    }
    code += 4 if .SHIFT in mouse.modifiers else 0
    code += 8 if .ALT in mouse.modifiers else 0
    code += 16 if .CTRL in mouse.modifiers else 0
    if sgr {
        return transmute([]byte)fmt.bprintf(buffer, "\e[<%d;%d;%d%c", code, x + 1, y + 1, 'm' if mouse.kind == .RELEASE else 'M')
    }
    if x > 222 || y > 222 || len(buffer) < 6 {
        return nil                                       // the old encoding has no room for it
    }
    if mouse.kind == .RELEASE {
        code = (code &~ 3) | 3
    }
    buffer[0], buffer[1], buffer[2] = 0x1b, '[', 'M'
    buffer[3], buffer[4], buffer[5] = u8(32 + code), u8(33 + x), u8(33 + y)
    return buffer[:6]
}

@(private)
MouseSend :: proc(p: ^Pane, r: tui.Rect, mouse: tui.Mouse) {
    modes: vt_lib.Modes = vt_lib.VtModes(&p.vt)
    if !p.active || p.exited || (mouse.kind == .DRAG && modes & {.MOUSE_DRAG, .MOUSE_ANY} == {}) || (mouse.kind == .MOVE && .MOUSE_ANY not_in modes) {
        return
    }
    buffer: [32]byte
    bytes: []byte = MouseBytes(mouse, clamp(mouse.x - r.x, 0, r.width - 1), clamp(mouse.y - r.y, 0, r.height - 1), .MOUSE_SGR in modes, buffer[:])
    if len(bytes) > 0 {
        pty_lib.PtyWrite(&p.pty, bytes)
    }
}

// Puts the cursor of copy mode at a cell of the pane.
@(private)
CopyPoint :: proc(p: ^Pane, x: int, y: int) {
    m: ^CopyMode = p.copy
    m.y = m.top + clamp(y, 0, p.vt.rows - 1)
    m.x = clamp(x, 0, m.columns - 1)
    CopyFollow(m, p.vt.rows)
}

@(private)
MouseSelectWindow :: proc(c: ^CommandContext, w: ^Window) {
    if w != nil && w != c.home.current {
        SessionSetCurrent(c.home, w)
    }
}

// A mouse event of a client. True when the screen may have changed.
ClientMouse :: proc(c: ^CommandContext, mouse: tui.Mouse) -> bool {
    if c.home == nil || c.read_only {
        return false                                     // tmux drops a read-only client's mouse before its bindings
    }
    HooksEnter(c)
    defer HooksLeave(c)
    return MouseHandle(c, mouse)
}

@(private)
MouseHandle :: proc(c: ^CommandContext, mouse: tui.Mouse) -> bool {
    s: ^Session = c.home
    if s == nil || c.prompt.kind != .NONE {
        return false
    }
    if OptionNumber(&s.options, "mouse") == 0 {
        return MousePassThrough(c, mouse)
    }
    MouseTick(c, true)                                   // what a double click selected is copied before anything else happens
    if c.popup.pane != nil {
        PopupMouse(c, mouse)
        return true
    }
    state: ^MouseState = &c.mouse
    c.session, c.window = s, s.current
    w: ^Window = s.current
    wheel: bool = mouse.kind == .WHEEL_UP || mouse.kind == .WHEEL_DOWN

    if c.menu.open {
        MenuMouse(c, mouse)
        return true
    }

    // the status line
    rows: int = c.rows if c.rows > 0 else s.rows + StatusRows(s)
    top: bool = StatusTop(s)
    status_first: int = 0 if top else rows - StatusRows(s)
    line: int = mouse.y - status_first
    if StatusRows(s) > 0 && line >= 0 && line < StatusRows(s) && state.drag == .NONE {
        // a line of a format (and every line under the first): a click goes where its `range=` says
        if format: string = StatusFormat(s, line); format != "" || line > 0 {
            if mouse.kind == .PRESS && mouse.button == .LEFT {
                range: StatusRange = StatusRangeAt(s, format, mouse.x, c.columns if c.columns > 0 else s.columns)
                switch range.kind {
                case .NONE:
                case .WINDOW:
                    CommandRunText(c, fmt.tprintf("select-window -t %d", range.id))
                case .PANE:
                    CommandRunText(c, fmt.tprintf("select-pane -t %%%d", range.id))
                case .SESSION:
                    CommandRunText(c, fmt.tprintf("switch-client -t '$%d'", range.id))
                }
            }
            return mouse.kind == .PRESS || mouse.kind == .WHEEL_UP || mouse.kind == .WHEEL_DOWN
        }
        #partial switch mouse.kind {
        case .PRESS:
            named: ^Window = StatusWindowAt(s, mouse.x, c.columns if c.columns > 0 else s.columns)
            if mouse.button == .LEFT {
                MouseSelectWindow(c, named)
            } else if mouse.button == .RIGHT && named != nil {
                MouseSelectWindow(c, named)
                state.x, state.y = mouse.x, mouse.y - (StatusRows(s) if top else 0)
                CommandRunText(c, "display-menu -M -x W -y W" + WINDOW_MENU)
            }
        case .WHEEL_UP:
            CommandRunText(c, "previous-window")
        case .WHEEL_DOWN:
            CommandRunText(c, "next-window")
        case:
            return false
        }
        return true
    }

    // from here on `y` counts from the top of the window
    mouse := mouse
    mouse.y -= StatusRows(s) if top else 0
    if c.tree.open {
        TreeMouse(c, mouse)
        return true
    }
    // and both count from the window's first cell, which may be off the screen
    off_x, off_y := WindowOffset(w, c.columns, rows - StatusRows(s))
    mouse.x += off_x
    mouse.y += off_y
    // a drag that began goes on with its pane, wherever the pointer is now
    if mouse.kind == .DRAG || mouse.kind == .RELEASE {
        index: int = -1
        for i in 0 ..< w.count {
            if w.panes[i].id == state.pane {
                index = i
            }
        }
        drag: MouseDrag = state.drag
        if mouse.kind == .RELEASE {
            state.drag = .NONE
        }
        if index < 0 {
            return false
        }
        p: ^Pane = w.panes[index]
        r: tui.Rect = WindowRect(w, p)
        switch drag {
        case .NONE:
            return false
        case .PROGRAM:
            MouseSend(p, r, mouse)
            return false
        case .BORDER:
            if mouse.kind == .DRAG {
                for border in state.borders[:state.border_count] {
                    LayoutMoveBorder(&w.layout, border.pane, border.kind, (mouse.x if border.kind == .LEFT_RIGHT else mouse.y) + border.offset)
                }
                WindowFit(w)
            }
        case .PENDING:
            if mouse.kind != .DRAG {
                return false
            }
            CopyModeEnter(p, false)
            CopyPoint(p, state.x - r.x, state.y - r.y)
            CopyCommand(c, p, "begin-selection", "")
            state.drag = .SELECT
            CopyPoint(p, mouse.x - r.x, mouse.y - r.y)
        case .SELECT:
            if p.copy == nil {
                state.drag = .NONE
                return true
            }
            if mouse.kind == .RELEASE {
                CopyCommand(c, p, "copy-pipe-and-cancel", "")
                return true
            }
            // past the top or the bottom of the pane the view follows
            if mouse.y < r.y {
                CopyCommand(c, p, "scroll-up", "")
            } else if mouse.y >= r.y + r.height {
                CopyCommand(c, p, "scroll-down", "")
            }
            CopyPoint(p, mouse.x - r.x, mouse.y - r.y)
        }
        return true
    }

    index, border := MouseFind(w, mouse.x, mouse.y)
    if border {
        if mouse.kind == .PRESS && mouse.button == .LEFT {
            MouseBordersAt(&w.layout, state, mouse.x, mouse.y)
            if state.border_count > 0 {
                state.drag, state.pane = .BORDER, state.borders[0].pane
            }
        }
        return false
    }
    if index < 0 {
        return false
    }
    p: ^Pane = w.panes[index]
    r: tui.Rect = WindowRect(w, p)
    if wheel {
        switch {
        case p.copy != nil:
            WindowSetActive(w, index)
            for _ in 0 ..< MOUSE_WHEEL_LINES {
                if p.copy != nil {
                    CopyCommand(c, p, "scroll-up" if mouse.kind == .WHEEL_UP else "scroll-down", "")
                }
            }
        case WantsMouse(p):
            MouseSend(p, r, mouse)
            return false
        case mouse.kind == .WHEEL_UP && !p.vt.in_alt:
            CopyModeEnter(p, true)
        case:
            return false
        }
        return true
    }
    if mouse.kind == .MOVE {
        if WantsMouse(p) {
            MouseSend(p, r, mouse)
        }
        return false
    }
    if mouse.kind != .PRESS {
        return false
    }
    WindowSetActive(w, index)
    state.pane, state.x, state.y = p.id, mouse.x, mouse.y
    if WantsMouse(p) {
        state.drag = .PROGRAM
        MouseSend(p, r, mouse)
        return true
    }
    if mouse.button == .MIDDLE && p.copy == nil {
        CommandRunText(c, "paste-buffer -p")
        return true
    }
    if mouse.button == .RIGHT {
        CommandRunText(c, "display-menu -M -x M -y M" + PANE_MENU)
    }
    if mouse.button != .LEFT {
        return true
    }
    now: time.Tick = time.tick_now()
    again: bool = state.clicks > 0 && mouse.x == state.last_x && mouse.y == state.last_y && time.tick_diff(state.last_press, now) < MOUSE_DOUBLE_CLICK
    state.clicks = state.clicks % 3 + 1 if again else 1
    state.last_press, state.last_x, state.last_y = now, mouse.x, mouse.y
    state.drag = .PENDING
    if state.clicks > 1 {
        state.drag = .NONE
        CopyModeEnter(p, false)
        CopyPoint(p, mouse.x - r.x, mouse.y - r.y)
        CopyCommand(c, p, "select-word" if state.clicks == 2 else "select-line", "")
        state.release_at = time.tick_add(now, MOUSE_SHOW_SELECTION)
        state.release_pane = p.id
    }
    return true
}

// Copies what a double or triple click selected once it was seen for a moment (`now`: at once). True when it did.
MouseTick :: proc(c: ^CommandContext, now: bool = false) -> bool {
    state: ^MouseState = &c.mouse
    if state.release_at == {} || (!now && time.tick_diff(state.release_at, time.tick_now()) < 0) || c.home == nil {
        return false
    }
    state.release_at = {}
    w: ^Window = c.home.current
    for p in w.panes[:w.count] {
        if p.id == state.release_pane && p.copy != nil {
            c.session, c.window = c.home, w
            CopyCommand(c, p, "copy-pipe-and-cancel", "")
            return true
        }
    }
    return false
}

@(test)
MouseBytesTest :: proc(t: ^testing.T) {
    buffer: [32]byte
    testing.expect_value(t, string(MouseBytes({kind = .PRESS, button = .LEFT}, 4, 2, true, buffer[:])), "\e[<0;5;3M")
    testing.expect_value(t, string(MouseBytes({kind = .RELEASE, button = .RIGHT, modifiers = {.CTRL}}, 0, 0, true, buffer[:])), "\e[<18;1;1m")
    testing.expect_value(t, string(MouseBytes({kind = .DRAG, button = .LEFT}, 1, 1, true, buffer[:])), "\e[<32;2;2M")
    testing.expect_value(t, string(MouseBytes({kind = .WHEEL_DOWN}, 1, 1, false, buffer[:])), "\e[Ma\"\"")
    testing.expect_value(t, string(MouseBytes({kind = .RELEASE, button = .LEFT}, 0, 0, false, buffer[:])), "\e[M#!!")
}

@(test)
MouseTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 100
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    testing.expect(t, CommandRunText(&c, "new-session -d -x 40 -y 10 -s m"), c.message)
    c.home = sv.sessions[0]
    testing.expect(t, CommandRunText(&c, "split-window -h"), c.message)
    w: ^Window = c.home.current
    left, right: ^Pane = w.panes[0], w.panes[1]

    Mouse :: proc(c: ^CommandContext, kind: tui.MouseKind, x: int, y: int, button: tui.MouseButton = .LEFT) -> bool {
        return ClientMouse(c, {kind = kind, button = button, x = x, y = y})
    }

    // nothing happens while the option is off, and the terminal is not asked for the mouse unless the program of the active pane is
    testing.expect(t, !Mouse(&c, .PRESS, 2, 2))
    testing.expect_value(t, w.active, 1)
    testing.expect(t, !ClientWantsMouse(&c))
    vt_lib.VtWrite(&left.vt, transmute([]byte)string("\e[?1000h\e[?1006h"))
    testing.expect(t, !ClientWantsMouse(&c), "the pane that asked is not the active one")
    vt_lib.VtWrite(&right.vt, transmute([]byte)string("\e[?1000h\e[?1006h"))
    testing.expect(t, ClientWantsMouse(&c))
    Mouse(&c, .PRESS, 2, 2)                              // on the other pane: nothing, it is not selected
    testing.expect_value(t, w.active, 1)
    vt_lib.VtWrite(&left.vt, transmute([]byte)string("\e[?1000l"))
    vt_lib.VtWrite(&right.vt, transmute([]byte)string("\e[?1000l"))
    testing.expect(t, !ClientWantsMouse(&c))
    testing.expect(t, CommandRunText(&c, "set -g mouse on"), c.message)

    // a click selects the pane, a drag of the border resizes
    Mouse(&c, .PRESS, 2, 2)
    Mouse(&c, .RELEASE, 2, 2)
    testing.expect_value(t, w.active, 0)
    border: int = WindowRect(w, left).width
    Mouse(&c, .PRESS, border, 3)
    Mouse(&c, .DRAG, border - 6, 3)
    Mouse(&c, .RELEASE, border - 6, 3)
    testing.expect_value(t, left.vt.columns, border - 6)
    testing.expect_value(t, right.vt.columns, 40 - (border - 6) - 1)

    // a drag selects and copies, the pane leaves copy mode
    vt_lib.VtWrite(&left.vt, transmute([]byte)string("\e[H\e[2Jalpha beta gamma\r\nsecond"))
    Mouse(&c, .PRESS, 0, 0)
    Mouse(&c, .DRAG, 5, 0)
    testing.expect(t, left.copy != nil)
    Mouse(&c, .RELEASE, 5, 0)
    testing.expect(t, left.copy == nil)
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "alpha")

    // two clicks copy the word, three the line, after a moment
    Mouse(&c, .PRESS, 7, 0)
    Mouse(&c, .RELEASE, 7, 0)
    Mouse(&c, .PRESS, 7, 0)
    testing.expect(t, left.copy != nil)
    testing.expect(t, !MouseTick(&c))
    testing.expect(t, MouseTick(&c, true))
    testing.expect(t, left.copy == nil)
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "beta")
    Mouse(&c, .PRESS, 7, 0)
    MouseTick(&c, true)
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "alpha beta gamma")

    // the wheel enters copy mode and scrolls; down past the end leaves
    for _ in 0 ..< 20 {
        vt_lib.VtWrite(&left.vt, transmute([]byte)string("\r\nline"))
    }
    Mouse(&c, .WHEEL_UP, 2, 2, .NONE)
    testing.expect(t, left.copy != nil)
    top: int = left.copy.top
    Mouse(&c, .WHEEL_UP, 2, 2, .NONE)
    testing.expect_value(t, left.copy.top, top - MOUSE_WHEEL_LINES)
    Mouse(&c, .WHEEL_DOWN, 2, 2, .NONE)
    Mouse(&c, .WHEEL_DOWN, 2, 2, .NONE)
    testing.expect(t, left.copy == nil)

    // a program that asked for the mouse gets it, and nothing is selected
    vt_lib.VtWrite(&left.vt, transmute([]byte)string("\e[?1000h\e[?1006h"))
    Mouse(&c, .PRESS, 1, 1)
    Mouse(&c, .DRAG, 4, 1)
    testing.expect(t, left.copy == nil)
    testing.expect_value(t, c.mouse.drag, MouseDrag.PROGRAM)
    Mouse(&c, .RELEASE, 4, 1)
    Mouse(&c, .WHEEL_UP, 1, 1, .NONE)
    testing.expect(t, left.copy == nil)

    // the status line: a click on a name selects its window, the wheel goes round
    testing.expect(t, CommandRunText(&c, "new-window -n second"), c.message)
    first: ^Window = c.home.windows[0]
    at: int = tui.TuiTextWidth(FormatExpand({c.home, c.home.current, -1}, "#{E:status-left}"))
    Mouse(&c, .PRESS, at, c.home.rows)
    testing.expect(t, c.home.current == first)
    Mouse(&c, .WHEEL_DOWN, 0, c.home.rows, .NONE)
    testing.expect(t, c.home.current != first)
}

// With `pane-border-status`, as tmux 3.6 does with the same clicks and drags; only the border under a status line on top is better here (tmux selects text there).
@(test)
MousePaneStatusTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 100
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    for text in ([]string{"new-session -d -x 24 -y 12 -s m", "set -g status off", "set -g mouse on"}) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    c.home = sv.sessions[0]

    // a new window of two panes with the status lines at `place`
    Window2 :: proc(c: ^CommandContext, place: string, split: string) -> ^Window {
        CommandRunText(c, "new-window")
        CommandRunText(c, fmt.tprintf("set -g pane-border-status %s", place))
        CommandRunText(c, fmt.tprintf("split-window %s", split))
        return c.home.current
    }
    Click :: proc(c: ^CommandContext, x: int, y: int) {
        ClientMouse(c, {kind = .PRESS, button = .LEFT, x = x, y = y})
        ClientMouse(c, {kind = .RELEASE, button = .LEFT, x = x, y = y})
        c.mouse.clicks = 0                               // the next one is not a double click
    }
    Drag :: proc(c: ^CommandContext, x: int, y: int, to_x: int, to_y: int) {
        ClientMouse(c, {kind = .PRESS, button = .LEFT, x = x, y = y})
        ClientMouse(c, {kind = .DRAG, button = .LEFT, x = to_x, y = to_y})
        ClientMouse(c, {kind = .RELEASE, button = .LEFT, x = to_x, y = to_y})
        c.mouse.clicks = 0
    }
    Sizes :: proc(w: ^Window, rows: bool) -> [2]int {
        a, b: ^Pane = w.panes[0], w.panes[1]
        return {a.vt.rows, b.vt.rows} if rows else {a.vt.columns, b.vt.columns}
    }

    // at the bottom: rows 0-5 the upper pane, 6 its status line, 7-10 the lower one, 11 its status line
    w: ^Window = Window2(&c, "bottom", "-v")
    testing.expect_value(t, Sizes(w, true), [2]int{6, 4})
    Click(&c, 10, 11)                                    // a status line selects nothing
    testing.expect_value(t, w.active, 1)
    Click(&c, 10, 0)
    testing.expect_value(t, w.active, 0)
    Drag(&c, 12, 11, 12, 3)                              // the last row is no border
    testing.expect_value(t, Sizes(w, true), [2]int{6, 4})
    Drag(&c, 2, 6, 2, 3)                                 // the status line between them is one, also on its text
    testing.expect_value(t, Sizes(w, true), [2]int{3, 7})
    Drag(&c, 12, 3, 12, 8)
    testing.expect_value(t, Sizes(w, true), [2]int{8, 2})
    for row in ([]int{0, 5, 11}) {
        w = Window2(&c, "bottom", "-h")
        Drag(&c, 12, row, 8, row)
        testing.expect_value(t, Sizes(w, false), [2]int{8, 15})
    }

    // on top: row 0 a status line, 1-5 the upper pane, 6 a status line, 7-11 the lower one
    w = Window2(&c, "top", "-v")
    testing.expect_value(t, Sizes(w, true), [2]int{5, 5})
    Click(&c, 10, 0)
    testing.expect_value(t, w.active, 1)
    Click(&c, 10, 1)
    testing.expect_value(t, w.active, 0)
    Drag(&c, 12, 6, 12, 3)
    testing.expect_value(t, Sizes(w, true), [2]int{2, 8})
    for row in ([]int{0, 5, 11}) {
        w = Window2(&c, "top", "-h")
        Drag(&c, 12, row, 8, row)
        testing.expect_value(t, Sizes(w, false), [2]int{12, 11} if row == 0 else [2]int{8, 15})
    }
}

// The sizes tmux 3.6 has after the same drags at a crossing of borders and beside it.
@(test)
MouseCrossingTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 100
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    for text in ([]string{"new-session -d -x 24 -y 12 -s m", "set -g status off", "set -g mouse on"}) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    c.home = sv.sessions[0]

    // from (x, y) four cells left and three down, in a new window with the left half (`cross`: both) split; the panes as "WxH@X,Y"
    Dragged :: proc(c: ^CommandContext, cross: bool, x: int, y: int) -> string {
        CommandRunText(c, "new-window")
        CommandRunText(c, "split-window -h")
        if cross {
            CommandRunText(c, "split-window -v")
        }
        CommandRunText(c, "select-pane -t 0")
        CommandRunText(c, "split-window -v")
        ClientMouse(c, {kind = .PRESS, button = .LEFT, x = x, y = y})
        ClientMouse(c, {kind = .DRAG, button = .LEFT, x = x - 4, y = y + 3})
        ClientMouse(c, {kind = .RELEASE, button = .LEFT, x = x - 4, y = y + 3})
        c.mouse.clicks = 0
        w: ^Window = c.home.current
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        for p in w.panes[:w.count] {
            r: tui.Rect = WindowRect(w, p)
            fmt.sbprintf(&out, "%dx%d@%d,%d ", r.width, r.height, r.x, r.y)
        }
        return strings.to_string(out)
    }
    testing.expect_value(t, Dragged(&c, false, 12, 6), "8x9@0,0 8x2@0,10 15x12@9,0 ")             // the end of a border on another
    testing.expect_value(t, Dragged(&c, false, 11, 6), "8x9@0,0 8x2@0,10 15x12@9,0 ")             // a cell beside it
    testing.expect_value(t, Dragged(&c, false, 10, 6), "12x9@0,0 12x2@0,10 11x12@13,0 ")
    testing.expect_value(t, Dragged(&c, false, 12, 5), "8x6@0,0 8x5@0,7 15x12@9,0 ")
    testing.expect_value(t, Dragged(&c, false, 11, 5), "12x6@0,0 12x5@0,7 11x12@13,0 ")           // in a pane
    testing.expect_value(t, Dragged(&c, true, 12, 6), "8x9@0,0 8x2@0,10 15x9@9,0 15x2@9,10 ")
    testing.expect_value(t, Dragged(&c, true, 11, 6), "8x9@0,0 8x2@0,10 15x6@9,0 15x5@9,7 ")
    testing.expect_value(t, Dragged(&c, true, 13, 6), "8x6@0,0 8x5@0,7 15x9@9,0 15x2@9,10 ")
    testing.expect_value(t, Dragged(&c, true, 14, 6), "12x6@0,0 12x5@0,7 11x9@13,0 11x2@13,10 ")
    testing.expect_value(t, Dragged(&c, true, 12, 3), "8x6@0,0 8x5@0,7 15x6@9,0 15x5@9,7 ")
}
