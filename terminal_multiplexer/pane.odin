package mux

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import pty_lib "pseudo_terminal"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

// A pane: a program in a pseudo terminal and the emulator that holds its screen. The memory of the screen, the history and the answers is taken from
// `allocator` when the pane opens and when its size changes (never while it runs), and given back when it closes.
Pane :: struct {
    id: int,
    pty: pty_lib.Pty,
    vt: vt_lib.Vt,
    cells: []tui.Cell,
    history: []tui.Cell,
    replies: []byte,
    clusters: []tui.Cluster,
    links: []tui.Link,
    allocator: mem.Allocator,
    history_lines: int,
    active: bool,                                        // the pty is open
    exited: bool,                                        // the program ended and all of its output was read
    exit_code: int,
    dead: bool,                                          // kept on screen after its program ended (`remain-on-exit`)
    dead_time: i64,
    folder: string,                                      // where the program started (`pane_start_path`)
    name: string,                                        // what a window without a name of its own is called while this pane is the active one
    copy: ^CopyMode,                                     // while the pane is in copy mode
    output: bool,                                        // the program wrote since `AlertsCheck` looked
    bells_seen: int,                                     // `vt.bells` when it looked
    clock: bool,                                         // `clock-mode`: the time is shown over it until a key comes
    pipe: ^PanePipe,                                     // `pipe-pane`: where its output goes too
    tap: ^[dynamic]byte,                                 // the server's, while a control client looks on (`ControlTap`)
    rename_seen: int,                                    // `vt.rename_version` when the window looked
    active_point: int,                                   // when the pane last became the active one of its window (bigger is later), what picks among neighbours
    passthrough: []byte,                                 // for `vt.passthrough`, made when `allow-passthrough` is first on
    focused: bool,                                       // `FocusUpdate`
    options: Options,                                    // `set-option -p`; read through `PaneOptions`
}

PANE_REPLIES :: 256
PANE_PASSTHROUGH :: 1 << 20                              // what a pane can pass on in one round: pictures are large
PANE_CLUSTERS :: 512                                     // different characters of several code points a pane can show at once
PANE_LINKS :: 64                                         // different OSC 8 links a pane can show at once (as tmux, which passes them on since 3.4)

// Opens the pane: the program in a pseudo terminal of the size: the one `start` names, else `command`, else
// the shell.
PaneOpen :: proc(p: ^Pane, id: int, command: []string, columns: int, rows: int, history_lines: int, allocator: mem.Allocator, start: PaneStart = {}) -> bool {
    p^ = {id = id, allocator = allocator, history_lines = history_lines}
    OptionsInit(&p.options, nil, allocator)
    p.cells = make([]tui.Cell, 2 * columns * rows, allocator)
    p.history = make([]tui.Cell, history_lines * columns, allocator)
    p.replies = make([]byte, PANE_REPLIES, allocator)
    p.clusters = make([]tui.Cluster, PANE_CLUSTERS, allocator)
    p.links = make([]tui.Link, PANE_LINKS, allocator)
    ok: bool = vt_lib.VtInit(&p.vt, {columns = columns, rows = rows, cells = p.cells, history = p.history, replies = p.replies, clusters = p.clusters, links = p.links})
    argv: []string = start.command if len(start.command) > 0 || start.line != "" else command
    ok = ok && pty_lib.PtyOpen(&p.pty, {command = argv, line = start.line, shell = start.shell, columns = columns, rows = rows, folder = start.folder, environment = start.environment})
    if !ok {
        PaneFree(p)
        return false
    }
    p.active = true
    p.name = strings.clone(ProgramName(argv[0] if len(argv) > 0 else LineWord(start.line) if start.line != "" else start.shell if start.shell != "" else pty_lib.DefaultShell()), allocator)
    p.folder = strings.clone(start.folder if start.folder != "" else os.get_working_directory(context.temp_allocator) or_else "", allocator)
    return true
}

@(private)
PaneFree :: proc(p: ^Pane) {
    CopyModeLeave(p)
    PanePipeClose(p)
    OptionsDestroy(&p.options)
    delete(p.passthrough, p.allocator)
    delete(p.cells, p.allocator)
    delete(p.history, p.allocator)
    delete(p.replies, p.allocator)
    delete(p.clusters, p.allocator)
    delete(p.links, p.allocator)
    delete(p.folder, p.allocator)
    delete(p.name, p.allocator)
    p.folder, p.name = "", ""
    p.cells, p.history, p.replies, p.clusters, p.links = nil, nil, nil, nil, nil
}

// The program of a line for the shell, as tmux's `parse_window_name` finds it: the first word, or what the first quotes hold.
@(private)
LineWord :: proc(line: string) -> string {
    word: string = line
    quoted: bool = strings.has_prefix(word, "\"")
    if quoted {
        word = word[1:]
    }
    if end := strings.index_byte(word, '"'); end >= 0 {
        word = word[:end]
    }
    word = strings.trim_left(strings.trim_prefix(word, "exec "), " -")
    if space := strings.index_byte(word, ' '); space >= 0 && !quoted {
        word = word[:space]
    }
    return word
}

@(private)
ProgramName :: proc(program: string) -> string {
    return strings.trim_suffix(program[strings.last_index_any(program, "/\\") + 1:], ".exe")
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
    PanePipeFlush(p)
    if !p.active || p.exited {
        return false
    }
    buffer: [8192]byte
    changed: bool
    for _ in 0 ..< 64 {                                  // a program that writes without end must not keep the others from being drawn
        count, status := pty_lib.PtyRead(&p.pty, buffer[:])
        if count > 0 {
            vt_lib.VtWrite(&p.vt, buffer[:count])
            PanePipeAdd(p, buffer[:count])
            if p.tap != nil {
                id, length := u32(p.id), u32(count)
                append(p.tap, u8(id), u8(id >> 8), u8(id >> 16), u8(id >> 24), u8(length), u8(length >> 8), u8(length >> 16), u8(length >> 24))
                append(p.tap, ..buffer[:count])
            }
            if answers := vt_lib.VtTakeReplies(&p.vt); len(answers) > 0 {
                pty_lib.PtyWrite(&p.pty, answers)
            }
            changed, p.output = true, true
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

// The folder the program is in now (temp memory): what it reported (OSC 7), else what the system tells about it, else where it started.
PaneFolder :: proc(p: ^Pane) -> string {
    if folder := vt_lib.VtFolder(&p.vt); folder != "" {
        return folder
    }
    if p.active && !p.exited {
        if folder, ok := pty_lib.PtyFolder(&p.pty); ok {
            return folder
        }
    }
    return p.folder
}

// A key typed to the pane.
PaneKey :: proc(p: ^Pane, key: tui.Key) {
    if !p.active || p.exited {
        return
    }
    buffer: [16]byte
    // `extended-keys`: off (nothing the program asks is heard), on, always (level 1 without asking). Server options, reached over the parents.
    level: int
    if option: int = OptionNumber(&p.options, "extended-keys"); option != 0 {
        level = max(p.vt.extended_keys, 1 if option == 2 else 0)
    }
    csi_u: bool = OptionNumber(&p.options, "extended-keys-format") == 0
    bytes: []byte = KeyBytes(key, .CURSOR_KEYS in vt_lib.VtModes(&p.vt), buffer[:], level, csi_u)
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
PaneNameTest :: proc(t: ^testing.T) {
    testing.expect_value(t, ProgramName(LineWord("cd src && make")), "cd")
    testing.expect_value(t, ProgramName(LineWord("exec /usr/bin/htop -d 5")), "htop")
    testing.expect_value(t, ProgramName(LineWord(`"C:\Program Files\x\tool.exe" -v`)), "tool")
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
