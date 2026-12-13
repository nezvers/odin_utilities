package mux

// `focus-events`: a pane has the focus when it is the active one of the current window of a session that a focused client looks at (tmux's
// `window_pane_update_focus`). A change is told to a program that asked for it (mode 1004) and to the `pane-focus-in`/`-out` hooks.

import "core:testing"
import pty_lib "../pseudo_terminal"
import vt_lib "../virtual_terminal"

// `seen`: the sessions that a focused client looks at. Cheap, run once a round.
FocusUpdate :: proc(sv: ^Server, seen: []^Session) {
    on: bool = OptionNumber(&sv.global, "focus-events") != 0
    for s in sv.sessions[:sv.count] {
        for w in s.windows[:s.count] {
            if w.links > 1 && WindowHolder(sv, w) != s {
                continue
            }
            // the session through which it is looked at
            looked: ^Session
            for other in seen {
                if on && other != nil && other.current == w {
                    looked = other
                }
            }
            for p, i in w.panes[:w.count] {
                focused: bool = looked != nil && i == w.active && !p.exited
                if focused == p.focused {
                    continue
                }
                p.focused = focused
                if !on {
                    continue                             // turned off: nobody hears of it
                }
                if .FOCUS in vt_lib.VtModes(&p.vt) && p.active && !p.exited {
                    report: string = "\x1b[I" if focused else "\x1b[O"
                    pty_lib.PtyWrite(&p.pty, transmute([]byte)report)
                }
                HookPush(sv, {name = "pane-focus-in" if focused else "pane-focus-out", session_id = (looked if looked != nil else s).id, window_id = w.id, pane_id = p.id})
            }
        }
    }
}

@(test)
FocusTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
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
    testing.expect(t, CommandRunText(&c, "split-window"), c.message)
    w: ^Window = s.current
    seen: []^Session = {s}

    // off (the default): no pane is told anything
    FocusUpdate(&sv, seen)
    testing.expect(t, !w.panes[0].focused && !w.panes[1].focused)
    testing.expect(t, CommandRunText(&c, "set -s focus-events on"), c.message)
    FocusUpdate(&sv, seen)
    testing.expect(t, !w.panes[0].focused && w.panes[1].focused)
    testing.expect(t, CommandRunText(&c, "select-pane -t 0"), c.message)
    FocusUpdate(&sv, seen)
    testing.expect(t, w.panes[0].focused && !w.panes[1].focused)
    // a window that is not the current one, and a client that looked away
    testing.expect(t, CommandRunText(&c, "new-window"), c.message)
    FocusUpdate(&sv, seen)
    testing.expect(t, !w.panes[0].focused && s.current.panes[0].focused)
    FocusUpdate(&sv, nil)
    testing.expect(t, !s.current.panes[0].focused)
}
