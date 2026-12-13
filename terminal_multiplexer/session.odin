package mux

import vt_lib "../virtual_terminal"
import "core:time"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"

SESSION_WINDOWS_MAX :: 32

// A session: windows with numbers (tmux's winlinks: the number is the window's place in the session, not its identity), the one that is current, and the
// stack of the windows that were current before (tmux's `lastw`). `windows` is sorted by number. The windows are allocated; they never move.
Session :: struct {
    folder: string,                                      // where new windows and panes start (owned), "": where the server is
    environment: Environment,                            // what its programs get over the server's environment
    windows: [SESSION_WINDOWS_MAX]^Window,
    count: int,
    numbers: [SESSION_WINDOWS_MAX]int,                   // the number of `windows[i]` here (tmux's window_index), in rising order
    current: ^Window,
    last: [SESSION_WINDOWS_MAX]^Window,                  // the latest first
    last_count: int,
    name: string,                                        // "" is shown as "0" (tmux numbers sessions that have no name)
    columns, rows: int,                                  // the size a new window gets
    server: ^Server,                                     // the counters (pane, window, session numbers, active points) and the global options are the server's
    id: int,                                             // tmux's $N
    created: i64,                                        // seconds since 1970
    activity: int,                                       // the server's counter when the session was last used (what "most recent session" means)
    input_tick: time.Tick,                               // the last key or mouse of a client on it, or a client's coming (`lock-after-time`)
    group: ^SessionGroup,                                // of `new-session -t` (the server's), nil: in none
    embedded: bool,                                      // made by SessionInit: lives in the caller's memory, `own_server` is its server
    own_server: Server,
    global: ^Options,                                    // `set-option -g`: the defaults of the session and of its windows (the server's)
    options: Options,                                    // the options of this session (`set-option` without -g); its parent is `global`, a window's is this
    history_lines: int,
    command: []string,
    allocator: mem.Allocator,
}

// A session of one window with one pane that has a server of its own (the way to have a single session: tests, one process programs). The session stays where
// it is; `SessionDestroy` ends it.
SessionInit :: proc(s: ^Session, columns: int, rows: int, command: []string, history_lines: int, allocator: mem.Allocator) -> bool {
    s^ = {columns = columns, rows = rows, command = command, history_lines = history_lines, allocator = allocator, embedded = true}
    ServerInit(&s.own_server, allocator)
    s.server = &s.own_server
    s.own_server.sessions[0] = s
    s.own_server.count = 1
    s.environment.allocator = allocator
    return SessionStart(s)
}

// Gives a session its options and its first window (the server has put it in its list).
@(private)
SessionStart :: proc(s: ^Session, start: PaneStart = {}, join: ^Session = nil) -> bool {
    s.global = &s.server.global
    OptionsInit(&s.options, s.global, s.allocator)
    s.id = s.server.next_session_id
    s.server.next_session_id += 1
    s.created = Now()
    if s.name == "" {
        s.name = strings.clone("0", s.allocator)        // the first session of a server of its own is named like tmux names it
    }
    if join != nil {
        // tmux makes a first window and replaces it with the group's: its numbers are used up
        s.server.next_window_id += 1
        s.server.next_pane_id += 1
        s.server.next_point += 1
        GroupJoin(s, join)
        return true
    }
    window, _ := SessionNewWindow(s, -1, "", nil, true, start)
    return window != nil
}

// The window with this number, nil when there is none.
SessionFind :: proc(s: ^Session, index: int) -> ^Window {
    for i in 0 ..< s.count {
        if s.numbers[i] == index {
            return s.windows[i]
        }
    }
    return nil
}

// The number the window has in the session (tmux's window_index), -1 when it is not in it.
WindowNumber :: proc(s: ^Session, window: ^Window) -> int {
    if s != nil && window != nil {
        for i in 0 ..< s.count {
            if s.windows[i] == window {
                return s.numbers[i]
            }
        }
    }
    return -1
}

// The first session in name order that has the window: what is done once for a window that several have is done for this one.
WindowHolder :: proc(sv: ^Server, window: ^Window) -> ^Session {
    for s in sv.sessions[:sv.count] {
        if WindowNumber(s, window) >= 0 {
            return s
        }
    }
    return nil
}

// Puts the window into the list at `number`, which is free.
@(private)
SessionInsert :: proc(s: ^Session, window: ^Window, number: int) {
    at: int
    for at < s.count && s.numbers[at] < number {
        at += 1
    }
    copy(s.windows[at + 1:s.count + 1], s.windows[at:s.count])
    copy(s.numbers[at + 1:s.count + 1], s.numbers[at:s.count])
    s.windows[at], s.numbers[at] = window, number
    s.count += 1
    window.links += 1
}

// The lowest free number from `from` on, wrapping (tmux's `winlink_next_index`).
@(private)
NextFreeIndex :: proc(s: ^Session, from: int) -> int {
    index: int = from
    for _ in 0 ..< SESSION_WINDOWS_MAX + 1 {
        if SessionFind(s, index) == nil {
            return index
        }
        index += 1
    }
    return -1
}

// Makes room right after (or before) a window: the numbers from there up to the first free one move up by one. Returns the free number (tmux's
// `winlink_shuffle_up`), -1 when there is no room.
SessionShuffleUp :: proc(s: ^Session, window: ^Window, before: bool) -> int {
    index: int = WindowNumber(s, window) + (0 if before else 1)
    last: int = index
    for SessionFind(s, last) != nil {
        last += 1
    }
    for ; last > index; last -= 1 {
        for i in 0 ..< s.count {
            if s.numbers[i] == last - 1 {
                s.numbers[i] = last
                break
            }
        }
    }
    return index
}

// A new window with one pane running `command` (the session's when nil). `index` -1 takes the lowest free number, else that number must be free. The new
// window becomes the current one when `focus` is set (tmux's `new-window` without `-d`). `reason` says why not.
SessionNewWindow :: proc(s: ^Session, index: int, name: string, command: []string, focus: bool, start: PaneStart = {}) -> (window: ^Window, reason: string) {
    if s.count >= SESSION_WINDOWS_MAX {
        return nil, "too many windows"
    }
    number: int = index
    if index < 0 {
        number = NextFreeIndex(s, OptionNumber(&s.options, "base-index"))
    } else if SessionFind(s, index) != nil {
        return nil, "index in use"
    }
    window = new(Window, s.allocator)
    start := start
    PaneDefaults(&start, &s.options)
    if !WindowInit(window, s.columns, s.rows, command if command != nil else s.command, OptionNumber(&s.options, "history-limit") if OptionSetAnywhere(&s.options, "history-limit") else s.history_lines, s.allocator, &s.server.next_pane_id, &s.server.next_point, start) {
        free(window, s.allocator)
        return nil, "cannot start the program"
    }
    window.id = s.server.next_window_id
    OptionsInit(&window.options, &s.options, s.allocator)
    WindowFit(window)                                    // `pane-border-status` takes a row
    s.server.next_window_id += 1
    if name != "" {
        WindowRename(window, name)
    } else if OptionNumber(&window.options, "automatic-rename") == 0 {
        WindowNameSync(window)
    }
    SessionInsert(s, window, number)
    GroupSync(s)
    if focus || s.current == nil {
        SessionSetCurrent(s, window)
    }
    return window, ""
}

@(private)
LastRemove :: proc(s: ^Session, window: ^Window) {
    for i in 0 ..< s.last_count {
        if s.last[i] == window {
            copy(s.last[i:s.last_count - 1], s.last[i + 1:s.last_count])
            s.last_count -= 1
            return
        }
    }
}

// Makes a window the current one; the one that was current is the last. 1: it is the current one already, -1: there is no such window, 0: done.
SessionSetCurrent :: proc(s: ^Session, window: ^Window) -> int {
    if window == nil {
        return -1
    }
    if window == s.current {
        return 1
    }
    window.alerts = {}
    LastRemove(s, window)
    if s.current != nil {
        LastRemove(s, s.current)
        copy(s.last[1:s.last_count + 1], s.last[:s.last_count])
        s.last[0] = s.current
        s.last_count += 1
    }
    s.current = window
    return 0
}

@(private)
CurrentPlace :: proc(s: ^Session) -> int {
    for i in 0 ..< s.count {
        if s.windows[i] == s.current {
            return i
        }
    }
    return 0
}

// The next window by number (the first after the last), `alert`: the next one with a flag. 0 when it moved.
SessionNext :: proc(s: ^Session, alert: bool = false) -> int {
    return SessionStep(s, 1, alert)
}

SessionPrevious :: proc(s: ^Session, alert: bool = false) -> int {
    return SessionStep(s, s.count - 1, alert)
}

@(private)
SessionStep :: proc(s: ^Session, step: int, alert: bool) -> int {
    if s.current == nil {
        return -1
    }
    at: int = CurrentPlace(s)
    for _ in 0 ..< s.count {
        at = (at + step) % s.count
        if !alert || s.windows[at].alerts != {} {
            return SessionSetCurrent(s, s.windows[at])
        }
    }
    return -1
}

// The window that was current before. -1 when there is none.
SessionLast :: proc(s: ^Session) -> int {
    if s.last_count == 0 {
        return -1
    }
    return SessionSetCurrent(s, s.last[0])
}

// Takes the window out of the session, and ends it with its panes when no other session has it. `sync`: its group loses it too (false when the caller puts
// something in its place and copies the list after, as tmux does for `-k`).
@(private)
SessionDrop :: proc(s: ^Session, window: ^Window, sync: bool = true) {
    SessionUnlink(s, window)
    if window.links == 0 {
        OptionsDestroy(&window.options)
        WindowDestroy(window)
        free(window, s.allocator)
    } else if sync {
        GroupSync(s)                                     // ends the window when only the group had it
    }
}

// Removes a window from the session (its panes end with its last session). When it was the current one the last window takes over, else the previous by number, else the next (tmux's
// `session_detach`). False when it was the only window: the session is over.
SessionKillWindow :: proc(s: ^Session, window: ^Window, renumber: bool = true, sync: bool = true) -> bool {
    if window == s.current && SessionLast(s) != 0 && SessionPrevious(s) != 0 {
        SessionNext(s)
    }
    SessionDrop(s, window, sync)
    if s.count == 0 {
        s.current = nil
        return false
    }
    if renumber {
        GroupRenumber(s)
    }
    return true
}

// The terminal of the session got another size: every window follows (new windows get this size too).
SessionResize :: proc(s: ^Session, columns: int, rows: int) {
    s.columns, s.rows = columns, rows
    for i in 0 ..< s.count {
        if WindowSizeOf(&s.windows[i].options) != .MANUAL {
            WindowResize(s.windows[i], columns, rows)
        }
    }
}

// Reads the output of every pane of every window (the ones that are not shown go on running); true when something changed.
SessionPump :: proc(s: ^Session) -> bool {
    changed: bool
    for i in 0 ..< s.count {
        changed = WindowPump(s.windows[i]) || changed
    }
    return changed
}

// Closes the panes whose program ended, and the windows that have none left. False when the session is over.
SessionReap :: proc(s: ^Session) -> bool {
    i: int
    for i < s.count {
        window: ^Window = s.windows[i]
        j: int
        for j < window.count {
            if pane := window.panes[j]; pane.exited && !pane.dead && !PaneRemain(s, window, j) {
                if window.count == 1 {
                    if !SessionKillWindow(s, window) {
                        return false
                    }
                    i -= 1                               // the next window is at this place now
                    break
                }
                WindowClosePane(window, j)
            } else {
                j += 1
            }
        }
        i += 1
    }
    return s.count > 0
}

// `remain-on-exit`: a pane whose program ended stays, with `remain-on-exit-format` under its last output, until it is killed or respawned (tmux's
// `server_destroy_pane`). False: it goes.
@(private)
PaneRemain :: proc(s: ^Session, w: ^Window, index: int) -> bool {
    p: ^Pane = w.panes[index]
    switch OptionNumber(PaneOptions(w, p), "remain-on-exit") {
    case 0:
        return false
    case 2:                                              // failed
        if p.exit_code == 0 {
            return false
        }
    }
    p.dead, p.dead_time = true, Now()
    if line := OptionText(PaneOptions(w, p), "remain-on-exit-format"); line != "" {
        shown: string = FormatExpand({s, w, index}, line)
        plain: strings.Builder = strings.builder_make(context.temp_allocator)
        for segment in StyleSegments(shown, {}) {
            strings.write_string(&plain, segment.text)
        }
        // on the last row, what was there scrolls up; no cursor in a dead pane
        text: string = fmt.tprintf("\e[r\e[%d;1H\r\n%s\e[?25l", p.vt.rows, strings.to_string(plain))
        vt_lib.VtWrite(&p.vt, transmute([]byte)text)
    }
    return true
}

// Numbers the windows from `base-index` on without gaps, in the order they have (tmux's `session_renumber_windows`: the stack of last windows follows the windows).
SessionRenumber :: proc(s: ^Session) {
    number: int = OptionNumber(&s.options, "base-index")
    for i in 0 ..< s.count {
        s.numbers[i] = number
        number += 1
    }
}

SessionDestroy :: proc(s: ^Session) {
    GroupLeave(s)                                        // first: the others of the group keep the windows
    for s.count > 0 {
        SessionKillWindow(s, s.windows[s.count - 1], false)
    }
    OptionsDestroy(&s.options)
    EnvironmentDestroy(&s.environment)
    delete(s.folder, s.allocator)
    s.folder = ""
    delete(s.name, s.allocator)
    s.name = ""
    if s.embedded {
        ServerDestroy(&s.own_server)
    }
}

// The window a target names: a number (`2`), `+` and `-` with an optional count (from the current one, wrapping), `!` or `{last}`, `{next}`, `{previous}`,
// `@3` (the window's own id), a name (the whole name first, then the start of one name), nothing: the current window.
SessionResolve :: proc(s: ^Session, target: string) -> (window: ^Window, ok: bool) {
    switch {
    case target == "" || target == "{active}":
        return s.current, s.current != nil
    case target == "!" || target == "{last}":
        return s.last[0], s.last_count > 0
    case target == "{next}":
        return s.windows[(CurrentPlace(s) + 1) % s.count], true
    case target == "{previous}":
        return s.windows[(CurrentPlace(s) + s.count - 1) % s.count], true
    case target[0] == '+' || target[0] == '-':
        step: int = 1
        if len(target) > 1 {
            valid: bool
            step, valid = strconv.parse_int(target[1:])
            if !valid {
                return nil, false
            }
        }
        if target[0] == '-' {
            step = -step
        }
        return s.windows[((CurrentPlace(s) + step) % s.count + s.count) % s.count], true
    case target[0] == '@':
        id, valid := strconv.parse_int(target[1:])
        for i in 0 ..< s.count {
            if valid && s.windows[i].id == id {
                return s.windows[i], true
            }
        }
        return nil, false
    }
    if number, valid := strconv.parse_int(target); valid {
        found: ^Window = SessionFind(s, number)
        return found, found != nil
    }
    for i in 0 ..< s.count {
        if s.windows[i].name == target {
            return s.windows[i], true
        }
    }
    found: ^Window
    for i in 0 ..< s.count {
        if strings.has_prefix(s.windows[i].name, target) {
            if found != nil {
                return nil, false                        // two names start like this
            }
            found = s.windows[i]
        }
    }
    return found, found != nil
}

@(test)
SessionTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 80, 24, command, 20, context.allocator))
    defer SessionDestroy(&s)
    one, _ := SessionNewWindow(&s, -1, "build", nil, true)
    two, _ := SessionNewWindow(&s, 5, "logs", nil, false)
    testing.expect_value(t, WindowNumber(&s, one), 1)
    testing.expect_value(t, WindowNumber(&s, two), 5)
    testing.expect(t, s.current == one)
    testing.expect_value(t, one.panes[0].id, 1)          // pane numbers are the session's
    testing.expect_value(t, two.panes[0].id, 2)
    _, reason := SessionNewWindow(&s, 5, "", nil, true)
    testing.expect_value(t, reason, "index in use")
    // a window after the first: the numbers from there move up
    testing.expect_value(t, SessionShuffleUp(&s, SessionFind(&s, 0), false), 1)
    testing.expect_value(t, WindowNumber(&s, one), 2)
    testing.expect_value(t, SessionFind(&s, 1), nil)
    window, ok := SessionResolve(&s, "log")
    testing.expect(t, ok && window == two)               // the start of a name
    window, ok = SessionResolve(&s, "!")
    testing.expect(t, ok && WindowNumber(&s, window) == 0)           // the window the new one took the place of
    testing.expect_value(t, SessionNext(&s), 0)
    testing.expect(t, s.current == two)
    testing.expect_value(t, SessionNext(&s), 0)          // wraps to the first
    testing.expect_value(t, WindowNumber(&s, s.current), 0)
    testing.expect_value(t, SessionLast(&s), 0)
    testing.expect(t, s.current == two)
    // killing the current window: the last one takes over
    testing.expect(t, SessionKillWindow(&s, two))
    testing.expect_value(t, WindowNumber(&s, s.current), 0)
    testing.expect_value(t, s.count, 2)
}
