package mux

import "core:mem"
import "core:testing"
import "core:time"
import pty_lib "../pty"
import tui "../tui"
import vt_lib "../vt"

// A pane: a program in a pseudo terminal and the emulator that holds its screen. The memory of the screen, the history and the answers is taken from
// `allocator` when the pane opens and when its size changes (never while it runs), and given back when it closes.
Pane :: struct {
    id: int,
    pty: pty_lib.Pty,
    vt: vt_lib.Vt,
    cells: []tui.Cell,
    history: []tui.Cell,
    replies: []byte,
    allocator: mem.Allocator,
    history_lines: int,
    active: bool,                                        // the pty is open
    exited: bool,                                        // the program ended and all of its output was read
    exit_code: int,
    active_point: int,                                   // when the pane last became the active one of its window (bigger is later), what picks among neighbours
}

PANE_REPLIES :: 256

// Opens the pane: the program (empty command: the shell) in a pseudo terminal of the size.
PaneOpen :: proc(p: ^Pane, id: int, command: []string, columns: int, rows: int, history_lines: int, allocator: mem.Allocator) -> bool {
    p^ = {id = id, allocator = allocator, history_lines = history_lines}
    p.cells = make([]tui.Cell, 2 * columns * rows, allocator)
    p.history = make([]tui.Cell, history_lines * columns, allocator)
    p.replies = make([]byte, PANE_REPLIES, allocator)
    ok: bool = vt_lib.VtInit(&p.vt, {columns = columns, rows = rows, cells = p.cells, history = p.history, replies = p.replies})
    ok = ok && pty_lib.PtyOpen(&p.pty, {command = command, columns = columns, rows = rows})
    if !ok {
        PaneFree(p)
        return false
    }
    p.active = true
    return true
}

@(private)
PaneFree :: proc(p: ^Pane) {
    delete(p.cells, p.allocator)
    delete(p.history, p.allocator)
    delete(p.replies, p.allocator)
    p.cells, p.history, p.replies = nil, nil, nil
}

// Ends the program and releases the pane.
PaneClose :: proc(p: ^Pane) {
    if p.active {
        pty_lib.PtyClose(&p.pty)
        p.active = false
    }
    PaneFree(p)
}

// Reads what the program wrote (all that is there, no waiting), lets the emulator answer, notices the end of the program. True when the screen may have changed.
PanePump :: proc(p: ^Pane) -> bool {
    if !p.active || p.exited {
        return false
    }
    buffer: [8192]byte
    changed: bool
    for _ in 0 ..< 64 {                                  // a program that writes without end must not keep the others from being drawn
        count, status := pty_lib.PtyRead(&p.pty, buffer[:])
        if count > 0 {
            vt_lib.VtWrite(&p.vt, buffer[:count])
            if answers := vt_lib.VtTakeReplies(&p.vt); len(answers) > 0 {
                pty_lib.PtyWrite(&p.pty, answers)
            }
            changed = true
            continue
        }
        if status == .CLOSED {
            alive, code := pty_lib.PtyAlive(&p.pty)
            if !alive {
                p.exited, p.exit_code = true, code
                changed = true
            }
        }
        break
    }
    return changed
}

// The pane got another size: the screen is made again (lines that wrapped are joined and cut at the new width) and the program is told.
PaneResize :: proc(p: ^Pane, columns: int, rows: int) -> bool {
    if columns == p.vt.columns && rows == p.vt.rows {
        return true
    }
    cells: []tui.Cell = make([]tui.Cell, 2 * columns * rows, p.allocator)
    scratch: []tui.Cell = make([]tui.Cell, vt_lib.VtReflowScratch(&p.vt), p.allocator)
    ok: bool = vt_lib.VtResize(&p.vt, columns, rows, cells, scratch)
    delete(scratch, p.allocator)
    if !ok {
        delete(cells, p.allocator)
        return false
    }
    delete(p.cells, p.allocator)
    p.cells = cells
    if p.active && !p.exited {
        pty_lib.PtyResize(&p.pty, columns, rows)
    }
    return true
}

// A key typed to the pane.
PaneKey :: proc(p: ^Pane, key: tui.Key) {
    if !p.active || p.exited {
        return
    }
    buffer: [16]byte
    bytes: []byte = KeyBytes(key, .CURSOR_KEYS in vt_lib.VtModes(&p.vt), buffer[:])
    if len(bytes) > 0 {
        pty_lib.PtyWrite(&p.pty, bytes)
    }
}

// Text pasted into the pane: wrapped in the bracketed paste marks when the program asked for them.
PanePaste :: proc(p: ^Pane, text: string) {
    if !p.active || p.exited {
        return
    }
    bracketed: bool = .BRACKETED_PASTE in vt_lib.VtModes(&p.vt)
    if bracketed {
        pty_lib.PtyWrite(&p.pty, transmute([]byte)string("\e[200~"))
    }
    pty_lib.PtyWrite(&p.pty, transmute([]byte)text)
    if bracketed {
        pty_lib.PtyWrite(&p.pty, transmute([]byte)string("\e[201~"))
    }
}

@(test)
PaneTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "echo pane works"}
    } else {
        command: []string = {"/bin/sh", "-c", "echo pane works"}
    }
    p: Pane
    testing.expect(t, PaneOpen(&p, 7, command, 40, 10, 100, context.allocator))
    started: time.Time = time.now()
    for !p.exited && time.since(started) < 10 * time.Second {
        PanePump(&p)
        pty_lib.PtyWait(&p.pty, 10)
    }
    testing.expect(t, p.exited)
    found: bool
    for y in 0 ..< 10 {
        if text := vt_lib.VtRowText(&p.vt, y); len(text) >= 10 && text[:10] == "pane works" {
            found = true
        }
    }
    testing.expect(t, found)
    testing.expect(t, PaneResize(&p, 30, 8))
    testing.expect_value(t, p.vt.columns, 30)
    PaneClose(&p)
}
