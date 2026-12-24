package mux

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

// Control mode (`mux -C`), tmux's: the client is a program. It writes commands as lines and reads each answer between `%begin` and `%end` or `%error`, what
// the programs write as `%output %pane ...` and what changed as `%` notifications. An empty line (or the end of its input) detaches it, `%exit` ends it.
//
// tmux raises a notification where the change is made. Here the server compares what there is with what the control clients were last told (`ControlSync`),
// so a change from anywhere (another client, a shell, a program that ended) is seen. What appears and goes between two looks is not told.
//
// Flow control: what a client has not read waits in a queue of its own (`ControlFlow`), in order. With `refresh-client -f pause-after=S` output that waited
// S seconds is dropped and its pane paused (`%pause`) until `refresh-client -A '%N:continue'`; output is then `%extended-output` with its age. A client
// that leaves too much unread is told to go.
//
// Subscriptions (`refresh-client -B name:what:format`): once a second the format is expanded for what was named (the session, a pane or window of it, or all
// of them) and `%subscription-changed` says the values that are new.

CONTROL_BACKLOG_MAX :: 16 << 20                          // of output a control client has not read
CONTROL_WINDOW :: 64 << 10                               // on its way to the client; the rest waits where it can still be dropped
CONTROL_TOO_FAR :: "too far behind"
CONTROL_ROWS :: 24                                       // of a session a control client makes, until `refresh-client -C` says otherwise
CONTROL_COLUMNS :: 80

@(private)
SeenSession :: struct {
    id: int,
    name: string,
    current: int,                                        // the window
}

@(private)
SeenWindow :: struct {
    id: int,
    name: string,
    layout: string,                                      // "layout visible-layout"
    flags: string,
    active: int,                                         // the pane
}

@(private)
SeenLink :: struct {
    session: int,
    window: int,
}

@(private)
SeenPane :: struct {
    id: int,
    window: int,
    mode: bool,                                          // in copy or view mode
}

@(private)
SeenBuffer :: struct {
    id: int,
    name: string,
}

@(private)
ControlEntry :: struct {
    pane: int,                                           // whose output, -1: a line that is sent as it is
    at: time.Tick,                                       // when it came
    text: string,                                        // owned: the line with its end, or the output already escaped
}

@(private)
ControlPaneState :: enum u8 {
    PAUSED,                                              // by `pause-after` or `-A %N:pause`, until `continue`
    OFF,                                                 // `-A %N:off`, until `on`
}

@(private)
ControlPaneFlags :: struct {
    id: int,
    states: bit_set[ControlPaneState],
}

@(private)
SubscriptionKind :: enum u8 {
    SESSION,                                             // `what` is empty
    PANE,                                                // `%N`
    PANES,                                               // `%*`
    WINDOW,                                              // `@N`
    WINDOWS,                                             // `@*`
}

// The value last told of one window or pane.
@(private)
SubscriptionValue :: struct {
    window: int,
    pane: int,
    value: string,                                       // owned
}

@(private)
Subscription :: struct {
    name: string,                                        // owned, as `format`
    format: string,
    kind: SubscriptionKind,
    id: int,                                             // of the pane or window named
    told: [dynamic]SubscriptionValue,
}

// What one control client asked for about its output and what it has not been sent yet.
ControlFlow :: struct {
    queue: [dynamic]ControlEntry,
    waiting: int,                                        // the bytes of the texts in `queue`
    pausing: bool,                                       // `pause-after` was asked for
    pause_after: time.Duration,
    no_output: bool,
    panes: [dynamic]ControlPaneFlags,                    // the ones that are paused or off
    notes: strings.Builder,                              // `%pause`, `%continue`: after the block of the command that asked
    subscriptions: [dynamic]Subscription,
    checked: time.Tick,                                  // when they were last looked at
}

SUBSCRIPTIONS_MAX :: 64                                  // of one client

@(private)
SubscriptionDestroy :: proc(sub: ^Subscription) {
    for told in sub.told {
        delete(told.value)
    }
    delete(sub.told)
    delete(sub.name)
    delete(sub.format)
}

// `refresh-client -B`: `name:what:format` subscribes (again: anew), a name alone ends it. As tmux, what cannot be read is passed over.
@(private)
ControlSubscribe :: proc(flow: ^ControlFlow, argument: string) {
    colon: int = strings.index_byte(argument, ':')
    name: string = argument if colon < 0 else argument[:colon]
    sub: Subscription
    if colon >= 0 {
        rest: string = argument[colon + 1:]
        second: int = strings.index_byte(rest, ':')
        if second < 0 {
            return
        }
        what: string = rest[:second]
        all: bool = len(what) == 2 && what[1] == '*'
        number: int
        ok: bool = true
        if len(what) > 1 && !all {
            number, ok = strconv.parse_int(what[1:], 10)
        }
        switch {
        case what == "":
            sub.kind = .SESSION
        case len(what) > 1 && what[0] == '%' && ok:
            sub.kind = .PANES if all else .PANE
        case len(what) > 1 && what[0] == '@' && ok:
            sub.kind = .WINDOWS if all else .WINDOW
        case:
            return
        }
        sub.id = number
        sub.format = rest[second + 1:]
    }
    for &old, i in flow.subscriptions {
        if old.name == name {
            SubscriptionDestroy(&old)
            ordered_remove(&flow.subscriptions, i)
            break
        }
    }
    if colon < 0 || name == "" || len(flow.subscriptions) >= SUBSCRIPTIONS_MAX {
        return
    }
    sub.name, sub.format = strings.clone(name), strings.clone(sub.format)
    append(&flow.subscriptions, sub)
    flow.checked = {}                                    // told at the next round
}

// The `%subscription-changed` lines of the values that are new, for a client that looks at `s`.
@(private)
ControlCheck :: proc(flow: ^ControlFlow, s: ^Session, out: ^strings.Builder) {
    for &sub in flow.subscriptions {
        // what was told and is still the same is moved over, the rest goes
        now: [dynamic]SubscriptionValue
        tell :: proc(out: ^strings.Builder, sub: ^Subscription, now: ^[dynamic]SubscriptionValue, s: ^Session, w: ^Window, pane: int) {
            value: string = FormatExpand({s, w if w != nil else s.current, pane}, sub.format)
            key: SubscriptionValue = {w.id if w != nil else -1, w.panes[pane].id if w != nil && pane >= 0 else -1, ""}
            same: bool
            for told in sub.told {
                same = same || told.window == key.window && told.pane == key.pane && told.value == value
            }
            key.value = strings.clone(value)
            append(now, key)
            if same {
                return
            }
            fmt.sbprintf(out, "%%subscription-changed %s $%d ", sub.name, s.id)
            switch {
            case w == nil:
                strings.write_string(out, "- - -")
            case pane < 0:
                fmt.sbprintf(out, "@%d %d -", w.id, WindowNumber(s, w))
            case:
                fmt.sbprintf(out, "@%d %d %%%d", w.id, WindowNumber(s, w), key.pane)
            }
            line, _ := strings.replace_all(value, "\n", " ", context.temp_allocator)
            fmt.sbprintf(out, " : %s\n", line)
        }
        if sub.kind == .SESSION {
            tell(out, &sub, &now, s, nil, -1)
        } else {
            for w in s.windows[:s.count] {
                #partial switch sub.kind {
                case .WINDOWS:
                    tell(out, &sub, &now, s, w, -1)
                case .WINDOW:
                    if w.id == sub.id {
                        tell(out, &sub, &now, s, w, -1)
                    }
                case:
                    for p, i in w.panes[:w.count] {
                        if sub.kind == .PANES || p.id == sub.id {
                            tell(out, &sub, &now, s, w, i)
                        }
                    }
                }
            }
        }
        for told in sub.told {
            delete(told.value)
        }
        delete(sub.told)
        sub.told = now
    }
}

@(private)
ControlFlowDestroy :: proc(flow: ^ControlFlow) {
    for entry in flow.queue {
        delete(entry.text)
    }
    delete(flow.queue)
    delete(flow.panes)
    for &sub in flow.subscriptions {
        SubscriptionDestroy(&sub)
    }
    delete(flow.subscriptions)
    strings.builder_destroy(&flow.notes)
    flow^ = {}
}

@(private)
ControlPaneStates :: proc(flow: ^ControlFlow, pane: int) -> bit_set[ControlPaneState] {
    for p in flow.panes {
        if p.id == pane {
            return p.states
        }
    }
    return {}
}

// Drops the output of a pane that waits.
@(private)
ControlDiscard :: proc(flow: ^ControlFlow, pane: int) {
    kept: int
    for entry in flow.queue {
        if entry.pane == pane {
            flow.waiting -= len(entry.text)
            delete(entry.text)
            continue
        }
        flow.queue[kept] = entry
        kept += 1
    }
    resize(&flow.queue, kept)
}

// `-A %N:state`, and `pause-after` pausing: the state is set or cleared, what waits of a paused or closed pane is gone.
@(private)
ControlPaneSet :: proc(flow: ^ControlFlow, pane: int, state: ControlPaneState, on: bool) {
    index: int = -1
    for p, i in flow.panes {
        if p.id == pane {
            index = i
        }
    }
    if index < 0 {
        if !on {
            return
        }
        index = len(flow.panes)
        append(&flow.panes, ControlPaneFlags{id = pane})
    }
    was: bool = state in flow.panes[index].states
    if on {
        flow.panes[index].states += {state}
        ControlDiscard(flow, pane)
    } else {
        flow.panes[index].states -= {state}
        if flow.panes[index].states == {} {
            unordered_remove(&flow.panes, index)
        }
    }
    if state == .PAUSED && was != on {
        fmt.sbprintf(&flow.notes, "%%%s %%%d\n", "pause" if on else "continue", pane)
    }
}

// One flag of `refresh-client -f` (tmux's client flags); those that mean nothing here are taken and ignored.
@(private)
ControlFlag :: proc(flow: ^ControlFlow, flag: string) {
    name: string = strings.trim_prefix(flag, "!")
    on: bool = len(name) == len(flag)
    value: string
    if at := strings.index_byte(name, '='); at >= 0 {
        name, value = name[:at], name[at + 1:]
    }
    switch name {
    case "pause-after":
        seconds, _ := strconv.parse_int(value, 10)
        flow.pausing, flow.pause_after = on, time.Duration(max(seconds, 0)) * time.Second
    case "no-output":
        flow.no_output = on
    }
}

// What the control clients know of the server.
ControlSeen :: struct {
    sessions: [dynamic]SeenSession,
    windows: [dynamic]SeenWindow,
    links: [dynamic]SeenLink,
    panes: [dynamic]SeenPane,
    buffers: [dynamic]SeenBuffer,
    clients: [SERVER_CLIENTS_MAX]int,                    // the session each looks at + 1, 0: no client
}

ControlState :: struct {
    seen: ControlSeen,
    arenas: [2]virtual.Arena,                            // of `seen` and of the look being taken
    arena: int,
    number: int,                                         // of the last command block
    tapped: [dynamic]byte,                               // what the panes wrote this round: pane (4 bytes), length (4), the bytes
}

@(private)
ControlDestroy :: proc(state: ^ControlState) {
    for &arena in state.arenas {
        virtual.arena_destroy(&arena)
    }
    delete(state.tapped)
}

@(private)
ControlLook :: proc(d: ^Daemon, seen: ^ControlSeen, allocator := context.allocator) {
    seen^ = {
        sessions = make([dynamic]SeenSession, allocator),
        windows = make([dynamic]SeenWindow, allocator),
        links = make([dynamic]SeenLink, allocator),
        panes = make([dynamic]SeenPane, allocator),
        buffers = make([dynamic]SeenBuffer, allocator),
    }
    for s in d.server.sessions[:d.server.count] {
        append(&seen.sessions, SeenSession{s.id, strings.clone(FormatExpand({s, s.current, -1}, "#{session_name}"), allocator), s.current.id if s.current != nil else -1})
        windows: for w in s.windows[:s.count] {
            append(&seen.links, SeenLink{s.id, w.id})
            for other in seen.windows {
                if other.id == w.id {
                    continue windows
                }
            }
            raw, _ := strings.replace_all(FormatExpand({s, w, -1}, "#{window_flags}"), "##", "#", context.temp_allocator)
            append(&seen.windows, SeenWindow{
                id = w.id,
                name = strings.clone(FormatExpand({s, w, -1}, "#{window_name}"), allocator),
                layout = strings.clone(FormatExpand({s, w, -1}, "#{window_layout} #{window_visible_layout}"), allocator),
                flags = strings.clone(raw, allocator),
                active = w.panes[w.active].id if w.count > 0 else -1,
            })
            for p in w.panes[:w.count] {
                append(&seen.panes, SeenPane{p.id, w.id, p.copy != nil})
            }
        }
    }
    for i in 0 ..< d.server.buffer_count {
        append(&seen.buffers, SeenBuffer{d.server.buffer_ids[i], strings.clone(d.server.buffer_names[i], allocator)})
    }
    for client, slot in d.clients {
        if client != nil && client.attached && !client.leaving && client.ctx.home != nil {
            seen.clients[slot] = client.ctx.home.id + 1
        }
    }
}

@(private)
SeenLinked :: proc(seen: ^ControlSeen, session: int, window: int) -> bool {
    return slice.contains(seen.links[:], SeenLink{session, window})
}

@(private)
SeenName :: proc(seen: ^ControlSeen, session: int) -> string {
    for s in seen.sessions {
        if s.id == session {
            return s.name
        }
    }
    return ""
}

// What changed, as one control client is told it (lines in `out`). `slot` is the client's.
@(private)
ControlNotify :: proc(out: ^strings.Builder, old: ^ControlSeen, new: ^ControlSeen, slot: int) {
    home: int = new.clients[slot] - 1
    unlinked :: proc(new: ^ControlSeen, old: ^ControlSeen, home: int, window: int) -> string {
        return "" if SeenLinked(new, home, window) || (SeenLinked(old, home, window) && !SeenLinked(new, home, window)) else "unlinked-"
    }
    for link in new.links {
        if SeenLinked(old, link.session, link.window) {
            continue
        }
        if link.session == home {
            fmt.sbprintf(out, "%%window-add @%d\n", link.window)
        } else if !SeenLinked(new, home, link.window) {
            fmt.sbprintf(out, "%%unlinked-window-add @%d\n", link.window)
        }
    }
    for link in old.links {
        if SeenLinked(new, link.session, link.window) {
            continue
        }
        if link.session == home {
            fmt.sbprintf(out, "%%window-close @%d\n", link.window)
        } else if !SeenLinked(new, home, link.window) && !SeenLinked(old, home, link.window) {
            fmt.sbprintf(out, "%%unlinked-window-close @%d\n", link.window)
        }
    }
    changed: bool = len(new.sessions) != len(old.sessions)
    for s in new.sessions {
        found: bool
        for was in old.sessions {
            if was.id != s.id {
                continue
            }
            found = true
            if was.name != s.name {
                fmt.sbprintf(out, "%%session-renamed $%d %s\n", s.id, s.name)
            }
            if was.current != s.current && s.current >= 0 {
                fmt.sbprintf(out, "%%session-window-changed $%d @%d\n", s.id, s.current)
            }
        }
        changed = changed || !found
    }
    if changed {
        strings.write_string(out, "%sessions-changed\n")
    }
    for client in 0 ..< SERVER_CLIENTS_MAX {
        if new.clients[client] == old.clients[client] {
            continue
        }
        if session: int = new.clients[client] - 1; session < 0 {
            if client != slot {
                fmt.sbprintf(out, "%%client-detached client-%d\n", client)
            }
        } else if client == slot {
            fmt.sbprintf(out, "%%session-changed $%d %s\n", session, SeenName(new, session))
        } else {
            fmt.sbprintf(out, "%%client-session-changed client-%d $%d %s\n", client, session, SeenName(new, session))
        }
    }
    for w in new.windows {
        for was in old.windows {
            if was.id != w.id {
                continue
            }
            if was.name != w.name {
                fmt.sbprintf(out, "%%%swindow-renamed @%d %s\n", unlinked(new, old, home, w.id), w.id, w.name)
            }
            if was.active != w.active && w.active >= 0 {
                fmt.sbprintf(out, "%%window-pane-changed @%d %%%d\n", w.id, w.active)
            }
            if was.layout != w.layout && SeenLinked(new, home, w.id) {
                fmt.sbprintf(out, "%%layout-change @%d %s %s\n", w.id, w.layout, w.flags)
            }
        }
    }
    for p in new.panes {
        for was in old.panes {
            if was.id == p.id && was.mode != p.mode {
                fmt.sbprintf(out, "%%pane-mode-changed %%%d\n", p.id)
            }
        }
    }
    for b in new.buffers {
        if !slice.contains(old.buffers[:], b) {
            fmt.sbprintf(out, "%%paste-buffer-changed %s\n", b.name)
        }
    }
    gone: for b in old.buffers {
        for other in new.buffers {
            if other.name == b.name {
                continue gone
            }
        }
        fmt.sbprintf(out, "%%paste-buffer-deleted %s\n", b.name)
    }
}

@(private)
ControlClients :: proc(d: ^Daemon) -> (count: int) {
    for client in d.clients {
        if client != nil && client.control && client.attached && !client.leaving {
            count += 1
        }
    }
    return
}

// Tells the control clients what changed since they were last told, and remembers what there is now.
@(private)
ControlSync :: proc(d: ^Daemon) {
    state: ^ControlState = &d.control
    next: int = 1 - state.arena
    virtual.arena_free_all(&state.arenas[next])
    now: ControlSeen
    ControlLook(d, &now, virtual.arena_allocator(&state.arenas[next]))
    for client, slot in d.clients {
        if client == nil || !client.control || !client.attached || client.leaving {
            continue
        }
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        ControlNotify(&out, &state.seen, &now, slot)
        ControlSend(client, strings.to_string(out))
    }
    state.seen, state.arena = now, next
}

// Lines go out in the order they were given: at once while the client keeps up, else behind what waits.
@(private)
ControlSend :: proc(client: ^DaemonClient, text: string) {
    if text == "" {
        return
    }
    ControlQueue(&client.flow, -1, text)
    ControlFlush(client)
}

@(private)
ControlQueue :: proc(flow: ^ControlFlow, pane: int, text: string) {
    append(&flow.queue, ControlEntry{pane, time.tick_now(), strings.clone(text)})
    flow.waiting += len(text)
}

// Moves what waits to the connection while there is room on it (`all`: whatever there is, before the last words). With `pause-after` a pane whose output
// has waited too long is paused.
@(private)
ControlFlush :: proc(client: ^DaemonClient, all: bool = false) {
    flow: ^ControlFlow = &client.flow
    sent: int
    for sent < len(flow.queue) && (all || len(client.wire.outbound) < CONTROL_WINDOW) {
        entry: ControlEntry = flow.queue[sent]
        text: string = entry.text
        if entry.pane >= 0 {
            age: i64 = i64(time.duration_milliseconds(time.tick_since(entry.at)))
            text = fmt.tprintf("%%extended-output %%%d %d : %s\n", entry.pane, age, entry.text) if flow.pausing else \
                fmt.tprintf("%%output %%%d %s\n", entry.pane, entry.text)
        }
        bytes: []byte = transmute([]byte)text
        for from := 0; from < len(bytes); from += PROTOCOL_PAYLOAD_MAX / 2 {
            WireSend(&client.wire, .OUTPUT, bytes[from:min(from + PROTOCOL_PAYLOAD_MAX / 2, len(bytes))])
        }
        flow.waiting -= len(entry.text)
        delete(entry.text)
        sent += 1
    }
    if sent > 0 {
        remove_range(&flow.queue, 0, sent)
    }
    for flow.pausing {
        late: int = -1
        for entry in flow.queue {
            if entry.pane >= 0 && time.tick_since(entry.at) > flow.pause_after {
                late = entry.pane
                break
            }
        }
        if late < 0 {
            break
        }
        ControlPaneSet(flow, late, .PAUSED, true)
        ControlQueue(flow, -1, strings.to_string(flow.notes))
        strings.builder_reset(&flow.notes)
    }
}

// `%output`: the bytes as they are, but the control characters and the backslash as `\ooo`.
@(private)
ControlEscape :: proc(out: ^strings.Builder, data: []byte) {
    start: int
    for b, i in data {
        if b >= ' ' && b != '\\' {
            continue
        }
        strings.write_bytes(out, data[start:i])
        strings.write_byte(out, '\\')
        strings.write_byte(out, '0' + b >> 6)
        strings.write_byte(out, '0' + (b >> 3) & 7)
        strings.write_byte(out, '0' + b & 7)
        start = i + 1
    }
    strings.write_bytes(out, data[start:])
}

// Before the panes are read: what they write is kept while a control client looks on.
@(private)
ControlTap :: proc(d: ^Daemon, on: bool) {
    for s in d.server.sessions[:d.server.count] {
        for w in s.windows[:s.count] {
            for p in w.panes[:w.count] {
                p.tap = &d.control.tapped if on else nil
            }
        }
    }
}

// After the panes were read: what they wrote goes to the clients whose session has their window.
@(private)
ControlDeliver :: proc(d: ^Daemon) {
    data: []byte = d.control.tapped[:]
    for len(data) >= 8 {
        pane: int = int(u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16 | u32(data[3]) << 24)
        length: int = int(u32(data[4]) | u32(data[5]) << 8 | u32(data[6]) << 16 | u32(data[7]) << 24)
        bytes: []byte = data[8:8 + length]
        data = data[8 + length:]
        window: int = -1
        for p in d.control.seen.panes {
            if p.id == pane {
                window = p.window
            }
        }
        escaped: strings.Builder = strings.builder_make(context.temp_allocator)
        ControlEscape(&escaped, bytes)
        for client, slot in d.clients {
            if client == nil || !client.control || !client.attached || client.leaving || !SeenLinked(&d.control.seen, d.control.seen.clients[slot] - 1, window) {
                continue
            }
            if client.flow.no_output || ControlPaneStates(&client.flow, pane) != {} {
                continue
            }
            ControlQueue(&client.flow, pane, strings.to_string(escaped))
            ControlFlush(client)
        }
    }
    clear(&d.control.tapped)
}

// A block: `%begin time number flags`, the answer, `%end` or `%error`. `flags` is 1 for a line the client wrote, 0 for the command it attached with.
@(private)
ControlBlock :: proc(d: ^Daemon, client: ^DaemonClient, message: string, ok: bool, flags: int) {
    d.control.number += 1
    now: i64 = Now()
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&out, "%%begin %d %d %d\n", now, d.control.number, flags)
    if message != "" {
        strings.write_string(&out, message)
        if !strings.has_suffix(message, "\n") {
            strings.write_byte(&out, '\n')
        }
    }
    fmt.sbprintf(&out, "%%%s %d %d %d\n", "end" if ok else "error", now, d.control.number, flags)
    ControlSend(client, strings.to_string(out))
}

// Runs a line of commands for a control client, a block for each and what it changed after it. True when all went well.
@(private)
ControlRun :: proc(d: ^Daemon, slot: int, text: string, flags: int) -> bool {
    client: ^DaemonClient = d.clients[slot]
    c: ^CommandContext = &client.ctx
    words: [COMMAND_WORDS_MAX]string
    bytes: [COMMAND_BYTES_MAX]byte
    commands: [COMMANDS_MAX]CommandRange
    count, _, reason, split := CommandSplit(text, words[:], bytes[:], commands[:], c)
    if !split {
        ControlBlock(d, client, fmt.tprintf("parse error: %s", reason), false, flags)
        return false
    }
    more: bool = c.more
    defer c.more = more
    for i in 0 ..< count {
        range: CommandRange = commands[i]
        command: []string = words[range.first:range.first + range.count]
        c.more = i < count - 1
        c.message, c.copied, c.waiting, c.printed, c.shell_output = "", "", 0, false, false
        ok: bool
        if c.read_only && !CommandReadOnly(command[0]) {
            c.message = "client is read-only"            // a control client is checked command by command, as tmux's queue does
        } else {
            ok = CommandRunText(c, "") && CommandRun(c, command)
        }
        message: string = c.message
        if !ok && !CommandKnown(command[0]) {
            message = fmt.tprintf("parse error: %s", message)
        }
        // its new size, its new session and what it asked of the server
        d.had_session = d.had_session || d.server.count > 0
        d.quit = d.quit || c.kill_server
        // as tmux does: what `run-shell` was told follows its block
        plain: bool = c.shell_output && ok
        ControlBlock(d, client, "" if plain else message, ok, flags)
        if plain {
            DaemonSetMessage(d, client, message)
        }
        ControlSend(client, strings.to_string(client.flow.notes))
        strings.builder_reset(&client.flow.notes)
        c.message = ""
        if c.control_size != {} {
            client.sized = true
            DaemonResize(client, c.control_size.x, c.control_size.y)
            c.control_size = {}
            DaemonLatest(client)
        }
        DaemonFit(d)
        ControlSync(d)
        if !ok {
            return false
        }
        if c.quit || c.kill_server {
            break
        }
        if c.waiting > 0 {                               // the rest runs when the wait is over
            WaitKeepRest(c, words[:], commands[i + 1:count])
            break
        }
    }
    return true
}

// A line the client wrote.
@(private)
ControlLine :: proc(d: ^Daemon, slot: int, line: string) {
    client: ^DaemonClient = d.clients[slot]
    if !client.control || !client.attached {
        return
    }
    if line == "" {
        DaemonLeave(d, slot, "")
        return
    }
    if client.ctx.home != nil {
        client.ctx.home.input_tick = time.tick_now()
    }
    DaemonLatest(client)
    ControlRun(d, slot, line, 1)
    DaemonAfterCommands(d, slot)
}

@(test)
ControlEscapeTest :: proc(t: ^testing.T) {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    ControlEscape(&out, transmute([]byte)string("a\\b\r\n\e[0mé"))
    testing.expect_value(t, strings.to_string(out), "a\\134b\\015\\012\\033[0mé")
}

// Subscriptions: told once, then only what is new; panes and windows each on their own.
@(test)
SubscriptionTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    flow: ControlFlow
    defer ControlFlowDestroy(&flow)
    c: CommandContext = {server = &sv, flow = &flow}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 80 -y 24 -s s"), c.message)
    s: ^Session = sv.sessions[0]
    said :: proc(flow: ^ControlFlow, s: ^Session) -> string {
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        ControlCheck(flow, s, &out)
        return strings.to_string(out)
    }
    testing.expect(t, CommandRunText(&c, "refresh-client -B 'n::#{session_windows}' -B 'w:@*:x#{window_panes}' -B 'p:%0:#{pane_width}:#{pane_index}'"), c.message)
    testing.expect_value(t, said(&flow, s), "%subscription-changed n $0 - - - : 1\n%subscription-changed w $0 @0 0 - : x1\n%subscription-changed p $0 @0 0 %0 : 80:0\n")
    testing.expect_value(t, said(&flow, s), "")
    testing.expect(t, CommandRunText(&c, "split-window -h"), c.message)
    testing.expect_value(t, said(&flow, s), "%subscription-changed w $0 @0 0 - : x2\n%subscription-changed p $0 @0 0 %0 : 40:0\n")
    testing.expect(t, CommandRunText(&c, "refresh-client -B n -B 'bad' -B 'q:?:x' -B 'all:%*:#{pane_id}'"), c.message)
    testing.expect_value(t, len(flow.subscriptions), 3)
    testing.expect_value(t, said(&flow, s), "%subscription-changed all $0 @0 0 %0 : %0\n%subscription-changed all $0 @0 0 %1 : %1\n")
}

// A client that does not read: output waits behind the window, with `pause-after` it is dropped and the pane paused until it asks again.
@(test)
ControlFlowTest :: proc(t: ^testing.T) {
    client: ^DaemonClient = new(DaemonClient)
    defer free(client)
    defer delete(client.wire.outbound)
    defer ControlFlowDestroy(&client.flow)
    said :: proc(client: ^DaemonClient) -> string {
        builder: strings.Builder = strings.builder_make(context.temp_allocator)
        data: []byte = client.wire.outbound[:]
        for len(data) >= 5 {
            length: int = int(u32(data[1]) | u32(data[2]) << 8 | u32(data[3]) << 16 | u32(data[4]) << 24)
            strings.write_bytes(&builder, data[5:5 + length])
            data = data[5 + length:]
        }
        clear(&client.wire.outbound)
        return strings.to_string(builder)
    }
    ControlFlag(&client.flow, "pause-after=1")
    resize(&client.wire.outbound, CONTROL_WINDOW)        // the client reads nothing
    ControlQueue(&client.flow, 3, "old")
    ControlSend(client, "%window-add @1\n")
    ControlQueue(&client.flow, 4, "new")
    testing.expect_value(t, len(client.flow.queue), 3)
    client.flow.queue[0].at = time.tick_add(time.tick_now(), -2 * time.Second)
    ControlFlush(client)
    testing.expect_value(t, ControlPaneStates(&client.flow, 3), bit_set[ControlPaneState]{.PAUSED})
    testing.expect_value(t, ControlPaneStates(&client.flow, 4), bit_set[ControlPaneState]{})
    clear(&client.wire.outbound)                         // it reads again: the old output is gone, the order holds
    ControlFlush(client)
    got: string = said(client)
    // the age of the output (milliseconds) is whatever passed since it was queued: 0 on an idle machine, more under load
    head: string = "%window-add @1\n%extended-output %4 "
    tail: string = " : new\n%pause %3\n"
    testing.expectf(t, strings.has_prefix(got, head) && strings.has_suffix(got, tail) && len(got) > len(head) + len(tail), "got %q", got)
    if len(got) > len(head) + len(tail) {
        age, age_ok := strconv.parse_int(got[len(head):len(got) - len(tail)])
        testing.expectf(t, age_ok && age >= 0 && age < 1000, "the age %q is not the time since it was queued", got[len(head):len(got) - len(tail)])
    }
    testing.expect_value(t, client.flow.waiting, 0)

    ControlPaneSet(&client.flow, 3, .PAUSED, false)
    testing.expect_value(t, strings.to_string(client.flow.notes), "%continue %3\n")
    testing.expect_value(t, len(client.flow.panes), 0)
    ControlFlag(&client.flow, "!pause-after")
    ControlFlag(&client.flow, "no-output")
    testing.expect(t, !client.flow.pausing && client.flow.no_output)
}

// A control client over a real connection (the server runs here): blocks, notifications, output, its size, its leaving.
@(test)
ControlModeTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    name: string = fmt.tprintf("test-control-%d", os.get_pid())
    d: ^Daemon = new(Daemon)
    defer free(d)
    reason, ok := DaemonInit(d, name, command, 50, "", context.allocator)
    testing.expect(t, ok, reason)
    if !ok {
        return
    }
    defer DaemonDestroy(d)

    client: Wire
    conn, connected := IpcConnect(name)
    testing.expect(t, connected)
    client.conn = conn
    defer WireClose(&client)
    size: [4]byte = SizeBytes(CONTROL_COLUMNS, CONTROL_ROWS)
    WireSend(&client, .CONTROL, CommandPayload("new-session -s work", {}, size[:]))

    seen: strings.Builder = strings.builder_make()
    defer strings.builder_destroy(&seen)
    until :: proc(d: ^Daemon, client: ^Wire, seen: ^strings.Builder, text: string) -> bool {
        started: time.Time = time.now()
        for time.since(started) < 10 * time.Second {
            DaemonStep(d, false)
            WirePoll(client)
            for {
                kind, payload, has := WireNext(client)
                if !has {
                    break
                }
                if kind == .OUTPUT || kind == .EXIT {
                    strings.write_bytes(seen, payload)
                }
                if kind == .EXIT {
                    strings.write_string(seen, "<exit>")
                }
            }
            if strings.contains(strings.to_string(seen^), text) {
                return true
            }
            thread.yield()
            IpcSleep(2)
        }
        return false
    }
    line :: proc(client: ^Wire, seen: ^strings.Builder, text: string) {
        strings.builder_reset(seen)
        WireSend(client, .LINE, transmute([]byte)text)
    }
    // the command it came with: a block, then what it made
    testing.expect(t, until(d, &client, &seen, "%session-changed $0 work\n"), strings.to_string(seen))
    said: string = strings.to_string(seen)
    testing.expect(t, strings.has_prefix(said, "%begin ") && strings.contains(said, " 1 0\n%end "), said)
    testing.expect(t, strings.contains(said, "%window-add @0\n%sessions-changed\n"), said)
    testing.expect_value(t, d.server.sessions[0].columns, CONTROL_COLUMNS)
    testing.expect_value(t, d.server.sessions[0].rows, CONTROL_ROWS)

    line(&client, &seen, "list-sessions -F '#{session_name}'")
    testing.expect(t, until(d, &client, &seen, " 2 1\nwork\n%end "), strings.to_string(seen))
    line(&client, &seen, "bogus")
    testing.expect(t, until(d, &client, &seen, "parse error: unknown command: bogus\n%error "), strings.to_string(seen))

    // a split: the answer first, then what changed
    line(&client, &seen, "split-window")
    testing.expect(t, until(d, &client, &seen, "%layout-change @0 "), strings.to_string(seen))
    said = strings.to_string(seen)
    testing.expect(t, strings.index(said, "%end ") < strings.index(said, "%window-pane-changed @0 %1\n"), said)

    // what a program writes
    line(&client, &seen, "send-keys -t %1 'echo from$((1))pane' Enter")
    testing.expect(t, until(d, &client, &seen, "%output %1 "), strings.to_string(seen))
    testing.expect(t, until(d, &client, &seen, "from"), strings.to_string(seen))

    // flow control: output carries its age; a paused pane says nothing until it is continued
    line(&client, &seen, "refresh-client -f pause-after=30")
    testing.expect(t, until(d, &client, &seen, "%end "), strings.to_string(seen))
    line(&client, &seen, "send-keys -t %1 'echo aged' Enter")
    testing.expect(t, until(d, &client, &seen, "%extended-output %1 "), strings.to_string(seen))
    line(&client, &seen, "refresh-client -A '%1:pause'")
    testing.expect(t, until(d, &client, &seen, "%pause %1\n"), strings.to_string(seen))
    line(&client, &seen, "refresh-client -A '%1:continue' -f '!pause-after'")
    testing.expect(t, until(d, &client, &seen, "%continue %1\n"), strings.to_string(seen))
    line(&client, &seen, "send-keys -t %1 'echo plain' Enter")
    testing.expect(t, until(d, &client, &seen, "%output %1 "), strings.to_string(seen))

    // a subscription is answered by itself
    line(&client, &seen, "refresh-client -B 'who::#{session_name}'")
    testing.expect(t, until(d, &client, &seen, "%subscription-changed who $0 - - - : work\n"), strings.to_string(seen))

    // `run-shell`: an empty block, then the output as it is; what `if-shell` runs has a block of its own; `-b` is a message
    line(&client, &seen, "run-shell 'echo told'")
    testing.expect(t, until(d, &client, &seen, "\ntold"), strings.to_string(seen))
    said = strings.to_string(seen)
    testing.expect(t, strings.index(said, "%end ") >= 0 && strings.index(said, "%end ") < strings.index(said, "told") && !strings.contains(said, "%message"), said)
    line(&client, &seen, "run-shell 'echo first' ; display-message -p second")
    testing.expect(t, until(d, &client, &seen, "\nsecond\n%end "), strings.to_string(seen))
    said = strings.to_string(seen)
    testing.expect(t, strings.index(said, "%end ") < strings.index(said, "first") && strings.index(said, "first") < strings.last_index(said, "%begin "), said)
    line(&client, &seen, "if-shell 'exit 0' 'display-message -p yes'")
    testing.expect(t, until(d, &client, &seen, "\nyes\n%end "), strings.to_string(seen))
    line(&client, &seen, "run-shell -b 'echo later'")
    testing.expect(t, until(d, &client, &seen, "%message later"), strings.to_string(seen))

    // the client's size is the windows'
    line(&client, &seen, "refresh-client -C 100x30")
    testing.expect(t, until(d, &client, &seen, "100x30,0,0"), strings.to_string(seen))
    testing.expect_value(t, d.server.sessions[0].columns, 100)
    testing.expect_value(t, d.server.sessions[0].rows, 30)

    // a change from a shell is told too
    shell: CommandContext = {server = &d.server, bindings = &d.bindings, slot = SERVER_CLIENTS_MAX - 1}
    strings.builder_reset(&seen)
    testing.expect(t, CommandRunText(&shell, "rename-window -t work shell ; set-buffer -b kept text"), shell.message)
    testing.expect(t, until(d, &client, &seen, "%window-renamed @0 shell\n%paste-buffer-changed kept\n"), strings.to_string(seen))

    // an empty line detaches, the session stays
    line(&client, &seen, "")
    testing.expect(t, until(d, &client, &seen, "<exit>"), strings.to_string(seen))
    testing.expect(t, strings.has_suffix(strings.to_string(seen), "<exit>"), strings.to_string(seen))
    testing.expect_value(t, d.server.count, 1)
}
