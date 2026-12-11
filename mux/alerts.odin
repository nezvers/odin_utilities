package mux

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import vt_lib "../vt"

// Bells, activity and silence in windows, after `alerts.c` of tmux 3.6: `monitor-bell`, `monitor-activity` and `monitor-silence` give a window its flags
// (`!`, `#`, `~`) while it is not the current one or nobody looks at its session, `bell-action`, `activity-action` and `silence-action` say when the hook runs
// and a client is told (`visual-bell` and the others: a message instead of the bell, or both). The flags go when the window becomes the current one.

ALERTS_MAX :: 32

AlertKind :: enum u8 {
    BELL,
    ACTIVITY,
    SILENCE,
}

// What the clients of a session are to be told.
Alert :: struct {
    kind: AlertKind,
    session: ^Session,
    window: int,                                         // its number
    current: bool,                                       // it is the session's current window
}

// The characters of the flags of a window, in the order tmux writes them (temp memory).
AlertFlags :: proc(w: ^Window) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    if .ACTIVITY in w.alerts {
        strings.write_byte(&out, '#')
    }
    if .BELL in w.alerts {
        strings.write_byte(&out, '!')
    }
    if .SILENCE in w.alerts {
        strings.write_byte(&out, '~')
    }
    return strings.to_string(out)
}

@(private)
AlertAction :: proc(s: ^Session, name: string, current: bool) -> bool {
    switch OptionNumber(&s.options, name) {              // none, any, current, other
    case 1:
        return true
    case 2:
        return current
    case 3:
        return !current
    }
    return false
}

// Looks at what the panes did since the last time. True when a flag changed. `Server.alerts` has what the clients are to be told.
AlertsCheck :: proc(sv: ^Server) -> (changed: bool) {
    sv.alert_count = 0
    now: time.Tick = time.tick_now()
    for s in sv.sessions[:sv.count] {
        attached: bool
        for home in sv.client_homes {
            attached = attached || home == s
        }
        // each kind is told once a time, also when several windows have it
        told: bit_set[AlertKind]
        for w in s.windows[:s.count] {
            output, bell: bool
            for p in w.panes[:w.count] {
                output = output || p.output
                p.output = false
                bell = bell || p.vt.bells != p.bells_seen
                p.bells_seen = p.vt.bells
            }
            if output || w.last_output == {} {
                w.last_output, w.silence_seen = now, false
                w.alerts -= {.SILENCE}
            }
            current: bool = w == s.current
            if current && attached && w.alerts != {} {
                w.alerts, changed = {}, true
            }
            silence: int = OptionNumber(&w.options, "monitor-silence")
            silent: bool = silence > 0 && !w.silence_seen && time.tick_diff(w.last_output, now) >= time.Duration(silence) * time.Second
            w.silence_seen = w.silence_seen || silent
            happened: [AlertKind]bool = {
                .BELL = bell && OptionNumber(&w.options, "monitor-bell") != 0,
                .ACTIVITY = output && .ACTIVITY not_in w.alerts && OptionNumber(&w.options, "monitor-activity") != 0,
                .SILENCE = silent,
            }
            for kind in AlertKind {
                if !happened[kind] {
                    continue
                }
                if !current || !attached {
                    changed = changed || kind not_in w.alerts
                    w.alerts += {kind}
                }
                actions: [AlertKind]string = {.BELL = "bell-action", .ACTIVITY = "activity-action", .SILENCE = "silence-action"}
                if !AlertAction(s, actions[kind], current) {
                    continue
                }
                hooks: [AlertKind]string = {.BELL = "alert-bell", .ACTIVITY = "alert-activity", .SILENCE = "alert-silence"}
                HookPush(sv, {name = hooks[kind], session_id = s.id, window_id = w.id, pane_id = -1})
                if kind not_in told && sv.alert_count < ALERTS_MAX {
                    told += {kind}
                    sv.alerts[sv.alert_count] = {kind, s, w.index, current}
                    sv.alert_count += 1
                }
            }
        }
    }
    return
}

// What a client of the session is told: whether its terminal rings and the message ("": none).
AlertTell :: proc(alert: Alert) -> (ring: bool, message: string) {
    names: [AlertKind]string = {.BELL = "visual-bell", .ACTIVITY = "visual-activity", .SILENCE = "visual-silence"}
    words: [AlertKind]string = {.BELL = "Bell", .ACTIVITY = "Activity", .SILENCE = "Silence"}
    visual: int = OptionNumber(&alert.session.options, names[alert.kind])    // off, on, both
    ring = visual != 1
    if visual != 0 {
        message = fmt.tprintf("%s in current window", words[alert.kind]) if alert.current else fmt.tprintf("%s in window %d", words[alert.kind], alert.window)
    }
    return
}

// The flags, the messages and the hooks as tmux 3.6 has them.
@(test)
AlertsTest :: proc(t: ^testing.T) {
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
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    for text in ([]string{"new-session -d -x 60 -y 10 -s k -n one", "new-window -d -n two", "new-window -d -n three"}) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    s: ^Session = sv.sessions[0]
    c.home = s
    sv.client_homes[0] = s
    one, two, three: ^Window = s.windows[0], s.windows[1], s.windows[2]
    // a pane that is on its own: what the test program writes comes at a time nobody knows
    Does :: proc(w: ^Window, text: string) {
        vt_lib.VtWrite(&w.panes[0].vt, transmute([]byte)text)
        w.panes[0].output = true
    }
    Names :: proc(sv: ^Server, s: ^Session) -> string {
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        for part in StatusParts(s, 120) {
            if part.window != nil {
                for segment in part.segments {
                    strings.write_string(&out, segment.text)
                }
                strings.write_byte(&out, '|')
            }
        }
        return strings.to_string(out)
    }
    AlertsCheck(&sv)

    // a bell is watched from the start, activity is not
    Does(two, "\a")
    testing.expect(t, AlertsCheck(&sv))
    testing.expect_value(t, two.alerts, bit_set[AlertKind]{.BELL})
    testing.expect_value(t, sv.alert_count, 1)
    ring, message := AlertTell(sv.alerts[0])
    testing.expect(t, ring && message == "", message)
    testing.expect_value(t, Names(&sv, s), "0:one*|1:two!|2:three |")
    testing.expect(t, StatusParts(s, 120)[3].segments[0].style != StatusParts(s, 120)[5].segments[0].style)

    // `monitor-activity` and `visual-activity`
    testing.expect(t, CommandRunText(&c, "set -g monitor-activity on"), c.message)
    testing.expect(t, CommandRunText(&c, "set -g visual-activity on"), c.message)
    Does(three, "text")
    AlertsCheck(&sv)
    testing.expect_value(t, three.alerts, bit_set[AlertKind]{.ACTIVITY})
    ring, message = AlertTell(sv.alerts[0])
    testing.expect(t, !ring)
    testing.expect_value(t, message, "Activity in window 2")
    testing.expect_value(t, Names(&sv, s), "0:one*|1:two!|2:three#|")

    // M-n and M-p go to the windows with a flag, which takes it away
    Press :: proc(c: ^CommandContext, name: string) {
        prefix: bool
        key, _ := KeyFromName(name)
        ClientKey(c, {code = .CHARACTER, character = 'b', modifiers = {.CTRL}}, &prefix)
        ClientKey(c, key, &prefix)
    }
    Press(&c, "M-n")
    testing.expect(t, s.current == two && two.alerts == {})
    Press(&c, "M-n")
    testing.expect(t, s.current == three && three.alerts == {})
    testing.expect(t, !CommandRunText(&c, "next-window -a"))
    Press(&c, "p")

    // the current window of a session that is looked at gets no flag; a bell there still rings
    Does(two, "\a")
    AlertsCheck(&sv)
    testing.expect_value(t, two.alerts, bit_set[AlertKind]{})
    testing.expect_value(t, sv.alert_count, 1)
    testing.expect(t, sv.alerts[0].current)

    // silence, once
    testing.expect(t, CommandRunText(&c, "set -w -t :0 monitor-silence 1"), c.message)
    AlertsCheck(&sv)
    one.last_output = time.tick_add(time.tick_now(), -2 * time.Second)
    AlertsCheck(&sv)
    testing.expect_value(t, one.alerts, bit_set[AlertKind]{.SILENCE})
    AlertsCheck(&sv)
    testing.expect_value(t, sv.alert_count, 0)
    testing.expect_value(t, Names(&sv, s), "0:one~|1:two*|2:three-|")
    testing.expect(t, CommandRunText(&c, "kill-session -C"), c.message)
    testing.expect_value(t, one.alerts, bit_set[AlertKind]{})
}
