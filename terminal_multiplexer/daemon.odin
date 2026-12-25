package mux

import "core:encoding/base64"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

_ :: log                                                 // used by test builds only (DaemonDraw)

// The server: it owns the sessions and the programs in them, and draws for every client attached to it. One thread: it looks at the connections and the programs,
// draws what changed, and sleeps a few milliseconds.

DAEMON_COLUMNS_MAX :: 500
DAEMON_ROWS_MAX :: 200
DAEMON_PREFIXED_STATUS_MS :: 1000                        // the status line is drawn again this often (formats can show what changes by itself)

TITLE_MAX :: 512

DaemonClient :: struct {
    wire: Wire,
    ctx: CommandContext,
    locked: bool,                                        // its terminal is the `lock-command`'s: nothing is drawn or typed
    unfocused: bool,                                     // its terminal said it lost the focus
    folder: string,                                      // of the client, `ctx` points at these
    environ: []string,
    screen: tui.Tui,
    memory: tui.MemoryBackend,
    cells: []tui.Cell,
    output: [32 * 1024]byte,
    events: [256]tui.Event,
    paste: [8192]byte,
    clusters: [256]tui.Cluster,
    links: [64]tui.Link,
    attached: bool,
    control: bool,                                       // a program in control mode: it is sent text, never a screen (`control.odin`)
    flow: ControlFlow,                                   // of a control client
    sized: bool,                                         // it said its size (`refresh-client -C`): only then the windows follow it
    leaving: bool,                                       // the last words are on their way
    message: string,                                     // shown instead of the status line until a key comes or `message_until`
    message_until: time.Tick,                            // `display-time` after it came, {}: with a key only
    mouse: bool,                                         // the client was told to report the mouse
    title: [TITLE_MAX]byte,                              // what its terminal was last told to call itself (`set-titles`)
    title_length: int,
    dirty: bool,
    drawn_at: i64,                                       // seconds since 1970: `status-interval` draws again after it, for the clock
    serial: int,                                         // `ClientView.serial`
    peer: Peer,                                          // who is on the other end, read with its first message (`DaemonAdmit`)
    admitted: bool,
    guest: bool,                                         // another user than the server's (`server-access`)
    read_only: bool,                                     // what the access list says for a guest; it goes into `ctx` when the client attaches
    seen_home: ^Session,                                 // the session it looked at the round before
    // test builds only: the bytes sent to the client also go through an emulator, every frame is compared with it (`DaemonDraw`)
    mirror: ^vt_lib.VtMirror,
    mirror_cells: []tui.Cell,
    mirror_frames: int,                                  // frames compared, so a test can tell the check ran
    mirror_size: [2]int,                                 //   and at which size the last one was
}

Daemon :: struct {
    listener: IpcListener,
    server: Server,
    bindings: Bindings,
    clients: [SERVER_CLIENTS_MAX]^DaemonClient,
    config_errors: strings.Builder,                      // what the configuration could not do, shown to the first client
    had_session: bool,
    control: ControlState,
    quit: bool,
    access_seen: int,                                    // the `Server.access_serial` the clients and the listener were checked against
    allocator: mem.Allocator,
}

// Starts to listen under `name` (the socket name, like `tmux -L`). `command` is what a new session runs when none is named, `config` a tmux configuration file
// (empty: none) that runs now, before there is a session, as tmux does it.
DaemonInit :: proc(d: ^Daemon, name: string, command: []string, history_lines: int, config: string, allocator: mem.Allocator) -> (reason: string, ok: bool) {
    d^ = {allocator = allocator}
    reason, ok = IpcListen(&d.listener, name)
    if !ok {
        return
    }
    ServerInit(&d.server, allocator)
    d.server.socket_path = IpcListenerPath(&d.listener, allocator)
    d.server.command = command
    d.server.history_lines = history_lines
    base: CommandContext = {server = &d.server, bindings = &d.bindings}
    CommandRunText(&base, "bind-key d detach-client")    // `DEFAULT_BINDINGS` has it; commands that need no session run without one
    CommandRunDefaults(&base)
    d.config_errors = strings.builder_make(allocator)
    if config != "" {
        data, error := os.read_entire_file(config, context.temp_allocator)
        if error == nil {
            CommandRunConfig(&base, string(data), &d.config_errors)
        } else {
            fmt.sbprintfln(&d.config_errors, "%s: no such file", config)
        }
    }
    PromptHistoryLoad(&d.server)                         // after the configuration, which sets the file
    return "", true
}

DaemonDestroy :: proc(d: ^Daemon) {
    for client, i in d.clients {
        if client != nil {
            DaemonDrop(d, i)
        }
    }
    IpcListenerClose(&d.listener)
    delete(d.server.socket_path, d.allocator)
    ServerDestroy(&d.server)
    strings.builder_destroy(&d.config_errors)
    ControlDestroy(&d.control)
}

@(private)
DaemonDrop :: proc(d: ^Daemon, slot: int) {
    client: ^DaemonClient = d.clients[slot]
    d.server.client_homes[slot] = nil
    d.server.client_who[slot] = {}
    PopupClose(&client.ctx)
    ServerWaitsDrop(&d.server, slot)
    if client.attached && !client.control {
        tui.TuiClose(&client.screen)
        tui.MemoryBackendDestroy(&client.memory)
    }
    delete(client.cells, d.allocator)
    if client.mirror != nil {
        delete(client.mirror_cells, d.allocator)
        free(client.mirror, d.allocator)
    }
    WireClose(&client.wire)
    delete(client.message, d.allocator)
    delete(client.folder, d.allocator)
    for entry in client.environ {
        delete(entry, d.allocator)
    }
    delete(client.environ, d.allocator)
    ControlFlowDestroy(&client.flow)
    free(client, d.allocator)
    d.clients[slot] = nil
}

// tmux's `server_loop`: `exit-empty` ends a server without sessions, `exit-unattached` one that no client looks at.
@(private)
DaemonDone :: proc(d: ^Daemon) -> bool {
    if OptionNumber(&d.server.global, "exit-unattached") != 0 {
        for client in d.clients {
            if client != nil && client.attached {
                return false
            }
        }
        return true
    }
    return d.server.count == 0 && OptionNumber(&d.server.global, "exit-empty") != 0
}

// `destroy-unattached`: the session the last client went away from ends. `keep-last` ends one only when its group keeps the windows, `keep-group` keeps the
// last one of a group.
@(private)
DaemonUnattached :: proc(d: ^Daemon, home: ^Session) {
    if home == nil || d.quit {
        return
    }
    for other in d.server.client_homes {
        if other == home {
            return
        }
    }
    for s in d.server.sessions[:d.server.count] {
        if s != home {
            continue
        }
        grouped: int = s.group.count if s.group != nil else 0
        value: int = OptionNumber(&s.options, "destroy-unattached")
        if value == 1 || value == 2 && grouped > 1 || value == 3 && grouped != 1 {
            HooksBaseline(&d.server)
            ServerKillSession(&d.server, s)
            HooksSync(&d.server, true)
        }
        return
    }
}

// Sends the client away: it prints `message` after it gave its terminal back.
@(private)
DaemonLeave :: proc(d: ^Daemon, slot: int, message: string) {
    client: ^DaemonClient = d.clients[slot]
    left: ^Session = client.ctx.home if client.attached else nil
    PopupClose(&client.ctx)
    if client.attached {
        if !client.control {
            tui.TuiClose(&client.screen)                 // the modes it set are taken back on the client's terminal
            DaemonFlushScreen(client)
            tui.MemoryBackendDestroy(&client.memory)
        }
        client.attached = false
        DaemonClientEvent(d, "client-detached", client.ctx.home)
    }
    d.server.client_homes[slot] = nil
    client.ctx.home = nil
    // a control client says `%exit` and needs no notice with it, only a reason
    words: string = "" if client.control && strings.has_prefix(message, "[") else message
    if client.control && message != CONTROL_TOO_FAR {
        ControlFlush(client, true)
    }
    WireSend(&client.wire, .EXIT, transmute([]byte)words)
    client.leaving = true
    DaemonUnattached(d, left)
}

// What programs passed through `allow-passthrough` goes to the clients that show their pane (`all`: whose session has its window), after the cells of
// this round so that they do not draw over it. A client far behind is left out.
@(private)
DaemonPassthrough :: proc(d: ^Daemon) {
    for s in d.server.sessions[:d.server.count] {
        for w in s.windows[:s.count] {
            for p, i in w.panes[:w.count] {
                if p.vt.passthrough_length == 0 {
                    continue
                }
                data: []byte = p.vt.passthrough[:p.vt.passthrough_length]
                p.vt.passthrough_length = 0
                everywhere: bool = OptionNumber(PaneOptions(w, p), "allow-passthrough") == 2
                for client in d.clients {
                    if client == nil || !client.attached || client.control || client.locked || WindowNumber(client.ctx.home, w) < 0 || len(client.wire.outbound) > 8 << 20 {
                        continue
                    }
                    home: ^Session = client.ctx.home
                    visible: bool = w == home.current && (!w.zoomed || i == w.active) && !client.ctx.tree.open && client.ctx.popup.pane == nil
                    if !visible && !everywhere {
                        continue
                    }
                    // the cursor is saved around it, so that what the client's `tui` knows of it stays true
                    before: string = "\x1b7"
                    if visible {
                        r: tui.Rect = WindowRect(w, p)
                        off_x, off_y := WindowOffset(w, client.ctx.columns, client.ctx.rows - StatusRows(home))
                        top: int = StatusRows(home) if StatusTop(home) else 0
                        before = fmt.tprintf("\x1b7\x1b[%d;%dH", max(top + r.y + p.vt.cursor.y - off_y, 0) + 1, max(r.x + p.vt.cursor.x - off_x, 0) + 1)
                    }
                    WireSend(&client.wire, .OUTPUT, transmute([]byte)before)
                    for from := 0; from < len(data); from += PROTOCOL_PAYLOAD_MAX / 2 {
                        WireSend(&client.wire, .OUTPUT, data[from:min(from + PROTOCOL_PAYLOAD_MAX / 2, len(data))])
                    }
                    after: string = "\x1b8"
                    WireSend(&client.wire, .OUTPUT, transmute([]byte)after)
                    WirePoll(&client.wire)
                }
            }
        }
    }
}

@(private)
DaemonFlushScreen :: proc(client: ^DaemonClient) {
    for from := 0; from < len(client.memory.written); from += PROTOCOL_PAYLOAD_MAX / 2 {
        WireSend(&client.wire, .OUTPUT, client.memory.written[from:min(from + PROTOCOL_PAYLOAD_MAX / 2, len(client.memory.written))])
    }
    clear(&client.memory.written)
}

@(private)
DaemonSetMessage :: proc(d: ^Daemon, client: ^DaemonClient, text: string) {
    if client.control {
        if text != "" && client.attached {
            rest: string = strings.trim_right(text, "\n")
            prefix: string = "" if client.ctx.shell_output else "%message "
            for line in strings.split_lines_iterator(&rest) {
                ControlSend(client, fmt.tprintf("%s%s\n", prefix, line))
            }
        }
        client.ctx.message, client.ctx.shell_output = "", false
        return
    }
    shown: string = ClientShow(&client.ctx, text) if client.attached else text
    if client.attached && shown != "" && client.ctx.home != nil {
        MessageLog(client.ctx.home.server, shown)
    }
    delete(client.message, d.allocator)
    client.message = strings.clone(shown, d.allocator) if shown != "" else ""
    delay: int = OptionNumber(&client.ctx.home.options, "display-time") if client.ctx.home != nil else 0
    client.message_until = time.tick_add(time.tick_now(), time.Duration(delay) * time.Millisecond) if delay > 0 else {}
    client.ctx.message = ""
    client.dirty = true
}

@(private)
DaemonResize :: proc(client: ^DaemonClient, columns: int, rows: int) {
    was_columns, was_rows := client.ctx.columns, client.ctx.rows
    client.ctx.columns = clamp(columns, 1, DAEMON_COLUMNS_MAX)
    client.ctx.rows = clamp(rows, 1, DAEMON_ROWS_MAX)
    if client.attached && !client.control {
        client.memory.columns, client.memory.rows = client.ctx.columns, client.ctx.rows
        tui.TuiPoll(&client.screen, 0)
        for {
            if _, has := tui.TuiNextEvent(&client.screen); !has {
                break
            }
        }
    }
    client.dirty = true
    if home: ^Session = client.ctx.home; client.attached && home != nil && (was_columns != client.ctx.columns || was_rows != client.ctx.rows) {
        HookPush(home.server, ClientEvent("client-resized", home))
        HooksDrain(&client.ctx)
    }
}

@(private)
ClientEvent :: proc(name: string, home: ^Session) -> HookEvent {
    return {name = name, session_id = home.id, window_id = -1, pane_id = -1, session_name = home.name}
}

// An event of a client that is not there to run it (it left): it runs on its own.
@(private)
DaemonClientEvent :: proc(d: ^Daemon, name: string, home: ^Session) {
    if home != nil {
        HookPush(&d.server, ClientEvent(name, home))
        DaemonHooks(d)
    }
}

// Runs the events no client's command raised: a program that ended, a client that left.
// The sessions a focused client looks at, for `focus-events`.
@(private)
DaemonFocus :: proc(d: ^Daemon) {
    seen: [SERVER_CLIENTS_MAX]^Session
    count: int
    for client in d.clients {
        if client != nil && client.attached && !client.unfocused && !client.locked && client.ctx.home != nil {
            seen[count] = client.ctx.home
            count += 1
        }
    }
    FocusUpdate(&d.server, seen[:count])
}

@(private)
DaemonHooks :: proc(d: ^Daemon) {
    if d.server.hooks.count == 0 {
        return
    }
    c: CommandContext = {server = &d.server, bindings = &d.bindings}
    HooksDrain(&c)
    d.quit = d.quit || c.kill_server
}

// Rings the terminals and shows the messages of what `AlertsCheck` found.
@(private)
DaemonAlerts :: proc(d: ^Daemon) {
    for alert in d.server.alerts[:d.server.alert_count] {
        ring, message := AlertTell(alert)
        for client in d.clients {
            if client == nil || client.leaving || !client.attached || client.control || client.locked || client.ctx.home != alert.session {
                continue
            }
            if ring {
                WireSend(&client.wire, .OUTPUT, {'\a'})
            }
            if message != "" {
                DaemonSetMessage(d, client, message)
            }
        }
    }
    d.server.alert_count = 0
}

// The client used the window it looks at: with `window-size latest` that window takes its size.
@(private)
DaemonLatest :: proc(client: ^DaemonClient) {
    if home: ^Session = client.ctx.home; client.attached && home != nil && home.current != nil {
        home.current.latest = client.serial
    }
}

// Locks what a command asked for and the sessions nobody typed at for `lock-after-time` seconds.
@(private)
DaemonLocks :: proc(d: ^Daemon) {
    for client in d.clients {
        if client == nil || !client.attached || client.control || client.leaving || client.locked || client.ctx.home == nil {
            continue
        }
        home: ^Session = client.ctx.home
        seconds: int = OptionNumber(&home.options, "lock-after-time")
        if seconds > 0 && home.input_tick != {} && time.tick_since(home.input_tick) >= time.Duration(seconds) * time.Second {
            home.input_tick = time.tick_now()
            LockSession(home)
        }
    }
    for client, slot in d.clients {
        wanted: bool = d.server.lock[slot]
        d.server.lock[slot] = false
        suspended: bool = d.server.suspend[slot]
        d.server.suspend[slot] = false
        if suspended && client != nil && client.attached && !client.control && !client.leaving && !client.locked {
            client.locked = true                         // nothing is drawn while it is stopped
            WireSend(&client.wire, .SUSPEND, nil)
        }
        if !wanted || client == nil || !client.attached || client.control || client.leaving || client.locked || client.ctx.home == nil {
            continue
        }
        command: string = OptionText(&client.ctx.home.options, "lock-command")
        if command != "" && len(command) <= LOCK_COMMAND_MAX {
            client.locked = true
            WireSend(&client.wire, .LOCK, transmute([]byte)command)
        }
    }
}

// Every window gets the size that the terminals of the attached clients ask for. True when one changed.
@(private)
DaemonFit :: proc(d: ^Daemon) -> bool {
    for slot in 0 ..< len(d.clients) {
        DaemonWho(d, slot)                               // what the commands of this round changed (`attach -r`)
    }
    // read-only clients have no say while a writable one is attached (tmux's `CLIENT_IGNORESIZE`)
    writable: bool
    for client in d.clients {
        writable = writable || (client != nil && client.attached && !client.leaving && !client.control && !client.ctx.read_only)
    }
    for client, slot in d.clients {
        if client == nil || !client.attached || client.leaving {
            d.server.client_views[slot] = {}
            continue
        }
        if client.control {
            // it has no status line: its windows are as large as it says (`client_views` is of a terminal)
            status: int = StatusRows(client.ctx.home) if client.ctx.home != nil else 0
            d.server.client_views[slot] = {client.serial, client.ctx.columns, client.ctx.rows + status} if client.sized else {}
        } else if writable && client.ctx.read_only {
            d.server.client_views[slot] = {}
        } else {
            d.server.client_views[slot] = {client.serial, client.ctx.columns, client.ctx.rows}
        }
        if client.ctx.home != client.seen_home {         // it came to another session
            client.seen_home = client.ctx.home
            if client.ctx.home != nil {
                client.ctx.home.input_tick = time.tick_now()
            }
            DaemonLatest(client)
        }
    }
    c: CommandContext = {server = &d.server, bindings = &d.bindings}
    changed: bool = ServerFit(&c)
    d.quit = d.quit || c.kill_server
    return changed
}

@(private)
DaemonAttach :: proc(d: ^Daemon, slot: int, payload: []byte, control: bool = false) {
    client: ^DaemonClient = d.clients[slot]
    if client.attached || len(payload) < 4 {
        return
    }
    columns, rows := SizeFrom(payload)
    info, text, read := PayloadRead(payload[4:])
    if !read {
        client.wire.dead = true
        return
    }
    client.folder = strings.clone(info.folder, d.allocator)
    client.environ = make([]string, len(info.environ), d.allocator)
    for entry, i in info.environ {
        client.environ[i] = strings.clone(entry, d.allocator)
    }
    client.ctx = {server = &d.server, bindings = &d.bindings, slot = slot, attached = true, folder = client.folder, environ = client.environ, outside = true, guest = client.guest, read_only = client.read_only}
    if !ReadOnlyAllows(&client.ctx, text) {
        DaemonLeave(d, slot, client.ctx.message)        // a read-only guest only attaches
        return
    }
    if control {
        client.control, client.unfocused = true, true
        client.ctx.flow = &client.flow
        ControlSync(d)                                   // the others are told what they missed, this one starts from here
        DaemonControlAttach(d, slot, text, columns, rows)
        return
    }
    DaemonResize(client, columns, rows)
    ok: bool = CommandRunText(&client.ctx, text)
    client.ctx.outside = false                           // what follows is typed at a session
    d.had_session = d.had_session || d.server.count > 0
    if !ok || client.ctx.home == nil {
        DaemonLeave(d, slot, client.ctx.message if client.ctx.message != "" else "no sessions")
        return
    }
    client.cells = make([]tui.Cell, 2 * DAEMON_COLUMNS_MAX * DAEMON_ROWS_MAX, d.allocator)
    tui.MemoryBackendInit(&client.memory, client.ctx.columns, client.ctx.rows, d.allocator)
    backend: tui.Backend = tui.TuiMemoryBackend(&client.memory)
    when ODIN_TEST {
        if client.mirror == nil {
            client.mirror = new(vt_lib.VtMirror, d.allocator)
            client.mirror_cells = make([]tui.Cell, 2 * DAEMON_COLUMNS_MAX * DAEMON_ROWS_MAX, d.allocator)
        }
        backend = vt_lib.VtMirrorBackend(client.mirror, backend, client.mirror_cells)
    }
    reason, opened := tui.TuiInit(&client.screen, {
        backend = backend,
        options = {.ALT_SCREEN, .SYNC_UPDATE},           // the client's terminal is set up by the client
        cells = client.cells,
        output = client.output[:],
        events = client.events[:],
        paste = client.paste[:],
        clusters = client.clusters[:],
        links = client.links[:],
    })
    if !opened {
        DaemonLeave(d, slot, reason)
        return
    }
    client.attached = true
    client.dirty = true
    d.server.client_serial += 1
    client.serial = d.server.client_serial
    if home: ^Session = client.ctx.home; home != nil {
        HookPush(&d.server, ClientEvent("client-session-changed", home))
        if strings.has_prefix(text, "attach") {          // as in tmux, `new-session` does not raise it
            HookPush(&d.server, ClientEvent("client-attached", home))
        }
        HooksDrain(&client.ctx)
    }
    if len(d.config_errors.buf) > 0 {
        client.ctx.printed = true                        // to be read at leisure, as tmux shows them
        DaemonSetMessage(d, client, strings.to_string(d.config_errors))
        strings.builder_reset(&d.config_errors)
    } else {
        DaemonSetMessage(d, client, client.ctx.message)
    }
}

// A control client: the command it comes with is its first block, then it is told what that made.
@(private)
DaemonControlAttach :: proc(d: ^Daemon, slot: int, text: string, columns: int, rows: int) {
    client: ^DaemonClient = d.clients[slot]
    client.ctx.columns, client.ctx.rows = columns, rows + 1          // a new session is `columns` x `rows`: the status line comes off
    ok: bool = CommandRunText(&client.ctx, text)
    client.ctx.outside = false
    client.ctx.rows = rows
    d.had_session = d.had_session || d.server.count > 0
    ok = ok && client.ctx.home != nil
    client.attached = ok
    ControlBlock(d, client, client.ctx.message, ok, 0)
    client.ctx.message = ""
    if !ok {
        DaemonLeave(d, slot, "")
        return
    }
    d.server.client_serial += 1
    client.serial = d.server.client_serial
    if len(d.config_errors.buf) > 0 {
        errors: string = strings.trim_right(strings.to_string(d.config_errors), "\n")
        for line in strings.split_lines_iterator(&errors) {
            ControlSend(client, fmt.tprintf("%%config-error %s\n", line))
        }
        strings.builder_reset(&d.config_errors)
    }
    if home: ^Session = client.ctx.home; home != nil {
        HookPush(&d.server, ClientEvent("client-session-changed", home))
        if strings.has_prefix(text, "attach") {
            HookPush(&d.server, ClientEvent("client-attached", home))
        }
        HooksDrain(&client.ctx)
    }
    DaemonFit(d)
    ControlSync(d)
}

@(private)
DaemonCommand :: proc(d: ^Daemon, slot: int, payload: []byte) {
    info, text, read := PayloadRead(payload)
    if !read {
        d.clients[slot].wire.dead = true
        return
    }
    client: ^DaemonClient = d.clients[slot]
    c: CommandContext = {server = &d.server, bindings = &d.bindings, slot = slot, folder = info.folder, environ = info.environ, input = info.input, outside = true, guest = client.guest, read_only = client.read_only}
    if !ReadOnlyAllows(&c, text) {
        DaemonReply(d, slot, &c, false)
        return
    }
    ok: bool = CommandRunText(&c, text)
    d.had_session = d.had_session || d.server.count > 0
    d.quit = d.quit || c.kill_server
    if c.waiting > 0 {                                   // it is answered when its `wait-for` is over (`DaemonWaits`)
        d.server.waits.list[c.waiting - 1].payload = slice.clone(payload, d.server.allocator)
        WireSend(&d.clients[slot].wire, .WAITING, nil)
        return
    }
    DaemonReply(d, slot, &c, ok)
}

@(private)
DaemonReply :: proc(d: ^Daemon, slot: int, c: ^CommandContext, ok: bool) {
    reply: []byte = make([]byte, 1 + len(c.message), context.temp_allocator)
    reply[0] = 2 if ok && c.raw else u8(ok)             // 2: as it is, no line end
    copy(reply[1:], c.message)
    WireSend(&d.clients[slot].wire, .REPLY, reply)
}

// A session a client looked at is gone: what `detach-on-destroy` says (off: the one used last, else the client leaves).
@(private)
DaemonCheckHomes :: proc(d: ^Daemon) {
    for client, slot in d.clients {
        if client == nil || client.leaving || !client.attached {
            continue
        }
        alive, last_alive: bool
        for i in 0 ..< d.server.count {
            alive = alive || d.server.sessions[i] == client.ctx.home
            last_alive = last_alive || d.server.sessions[i] == client.ctx.last_session
        }
        if !last_alive {
            client.ctx.last_session = nil
        }
        if alive {
            continue
        }
        other: ^Session = ServerNewest(&d.server, nil)
        if other != nil && OptionNumber(&d.server.global, "detach-on-destroy") == 0 {
            client.ctx.home, client.ctx.session = other, other
            client.dirty = true
            HookPush(&d.server, ClientEvent("client-session-changed", other))
            HooksDrain(&client.ctx)
        } else {
            client.ctx.home = nil
            DaemonLeave(d, slot, "[exited]")
        }
    }
}

// What a copy command took goes to the client's terminal as OSC 52, which puts it on the system's clipboard (`set -g set-clipboard off`: not).
@(private)
DaemonCopy :: proc(d: ^Daemon, client: ^DaemonClient) {
    text: string = client.ctx.copied
    client.ctx.copied = ""
    if client.control {
        return
    }
    setting, _ := OptionShow(&d.server.global, "set-clipboard")
    if text == "" || setting == "off" || len(text) > CLIPBOARD_BYTES_MAX {
        return
    }
    encoded: string = base64.encode(transmute([]byte)text, allocator = context.temp_allocator)
    sequence: string = strings.concatenate({"\e]52;c;", encoded, "\a"}, context.temp_allocator)
    WireSend(&client.wire, .OUTPUT, transmute([]byte)sequence)
}

CLIPBOARD_BYTES_MAX :: 100_000

ACCESS_REFUSED :: "access not allowed"

// Who sent the first message, and whether `server-access` lets it in (tmux's `server_acl_join`). A peer that cannot be named is refused.
@(private)
DaemonAdmit :: proc(d: ^Daemon, slot: int) -> bool {
    client: ^DaemonClient = d.clients[slot]
    PeerOf(&client.wire.conn, &client.peer)
    entry: ^AccessEntry = AccessCheck(&d.server, &client.peer)
    if entry == nil {
        return false
    }
    client.admitted = true
    client.guest = !AccessOwner(client.peer.user)
    client.read_only = client.guest && entry.read_only
    DaemonWho(d, slot)
    return true
}

// What formats tell of a client (`ClientWho`): called when it comes, before its messages are handled and once a round.
@(private)
DaemonWho :: proc(d: ^Daemon, slot: int) {
    client: ^DaemonClient = d.clients[slot]
    if client == nil {
        d.server.client_who[slot] = {}
        return
    }
    d.server.client_who[slot] = {
        user = client.peer.user if client.peer.known else {},
        attached = client.attached,
        focused = client.attached && !client.unfocused,
        control = client.control,
        read_only = client.ctx.read_only if client.attached else client.read_only,
    }
}

// The access list changed: a client that is no longer in it is sent away, a guest becomes read-only or writable as its entry says (tmux's
// `server_acl_update`; unlike it, the server's own clients keep an `attach -r`), and the pipe or socket lets in who is listed now.
@(private)
DaemonAccessUpdate :: proc(d: ^Daemon) {
    d.access_seen = d.server.access_serial
    for client, slot in d.clients {
        if client == nil || !client.admitted || client.leaving {
            continue
        }
        entry: ^AccessEntry = AccessCheck(&d.server, &client.peer)
        if entry == nil {
            DaemonLeave(d, slot, ACCESS_REFUSED)
            continue
        }
        if client.guest {
            client.read_only = entry.read_only
            client.ctx.read_only = entry.read_only
            client.dirty = true
        }
    }
    guests: [ACCESS_MAX]UserId
    IpcListenerAllow(&d.listener, guests[:AccessGuests(&d.server, guests[:])])
}

@(private)
DaemonHandle :: proc(d: ^Daemon, slot: int, kind: MessageKind, payload: []byte) {
    client: ^DaemonClient = d.clients[slot]
    #partial switch kind {
    case .ATTACH, .COMMAND, .CONTROL:
        if !client.admitted && !DaemonAdmit(d, slot) {
            if kind == .COMMAND {
                reply: []byte = make([]byte, 1 + len(ACCESS_REFUSED), context.temp_allocator)
                copy(reply[1:], ACCESS_REFUSED)
                WireSend(&client.wire, .REPLY, reply)
            } else {
                DaemonLeave(d, slot, ACCESS_REFUSED)
            }
            return
        }
        if len(payload) < 1 || payload[0] != PROTOCOL_VERSION {
            if kind != .COMMAND {
                DaemonLeave(d, slot, PROTOCOL_MISMATCH)
            } else {
                reply: []byte = make([]byte, 1 + len(PROTOCOL_MISMATCH), context.temp_allocator)
                copy(reply[1:], PROTOCOL_MISMATCH)
                WireSend(&client.wire, .REPLY, reply)
            }
        } else if kind != .COMMAND {
            DaemonAttach(d, slot, payload[1:], kind == .CONTROL)
        } else {
            DaemonCommand(d, slot, payload[1:])
        }
    case .LINE:
        ControlLine(d, slot, string(payload))
    case .UNLOCK:
        if client.attached && client.locked {
            client.locked = false
            // the terminal was somebody else's: everything on it is drawn and told again
            tui.TuiResizeScreen(&client.screen, client.ctx.columns, client.ctx.rows)
            client.title_length, client.mouse, client.dirty = 0, false, true
            if client.ctx.home != nil {
                client.ctx.home.input_tick = time.tick_now()
            }
        }
    case:
        event, ok := EventDecode(kind, payload)
        if !ok || !client.attached || client.control {
            return
        }
        if _, resize := event.(tui.Resize); client.locked && !resize {
            return
        }
        #partial switch e in event {
        case tui.Key, tui.Paste, tui.Mouse:
            if client.ctx.home != nil {
                client.ctx.home.input_tick = time.tick_now()
            }
        }
        #partial switch e in event {
        case tui.Key:
            DaemonSetMessage(d, client, "")
            client.ctx.copied = ""
            ClientKey(&client.ctx, e)
            DaemonLatest(client)
            DaemonAfterCommands(d, slot)
        case tui.Paste:
            ClientPaste(&client.ctx, e.text)
            DaemonLatest(client)
            client.dirty = true
        case tui.Mouse:
            client.ctx.copied = ""
            DaemonLatest(client)
            if ClientMouse(&client.ctx, e) {
                DaemonSetMessage(d, client, client.ctx.message)
            }
            DaemonCopy(d, client)
        case tui.Resize:
            DaemonResize(client, e.columns, e.rows)
            DaemonLatest(client)
        case tui.Focus:
            DaemonLatest(client)
            client.unfocused = !e.gained
            if home: ^Session = client.ctx.home; home != nil {
                HookPush(&d.server, ClientEvent("client-focus-in" if e.gained else "client-focus-out", home))
                HooksDrain(&client.ctx)
                DaemonAfterCommands(d, slot)
            }
        }
    }
}

// What the commands of a client asked of the server: to copy, to end, to let it go, to show an answer.
@(private)
DaemonAfterCommands :: proc(d: ^Daemon, slot: int) {
    client: ^DaemonClient = d.clients[slot]
    DaemonCopy(d, client)
    if client.ctx.kill_server {
        d.quit = true
    } else if client.ctx.quit {
        DaemonLeave(d, slot, fmt.tprintf("[detached (from session %s)]", client.ctx.home.name) if client.ctx.home != nil else "[exited]")
    } else if client.ctx.message != "" {
        DaemonSetMessage(d, client, client.ctx.message)
    }
}

// The `wait-for`s that are over: what was behind them runs, and a shell that waited gets its answer. True when one was.
@(private)
DaemonWaits :: proc(d: ^Daemon) -> (changed: bool) {
    for {
        waiter := ServerWaitEnded(&d.server) or_break
        defer WaiterDestroy(&d.server, &waiter)
        changed = true
        client: ^DaemonClient = d.clients[waiter.slot]
        if client == nil || client.leaving {
            continue
        }
        if !waiter.shell {
            client.ctx.message, client.ctx.copied = "", ""
            if client.control {
                ControlRun(d, waiter.slot, waiter.rest, 1)   // a block for each, as for a line it wrote
            } else {
                CommandRunText(&client.ctx, waiter.rest)
            }
            DaemonAfterCommands(d, waiter.slot)
            continue
        }
        info, _, read := PayloadRead(waiter.payload)
        if !read {
            continue
        }
        c: CommandContext = {server = &d.server, bindings = &d.bindings, slot = waiter.slot, folder = info.folder, environ = info.environ, input = info.input, outside = true}
        ok: bool = CommandRunText(&c, waiter.rest)
        d.quit = d.quit || c.kill_server
        if c.waiting > 0 {                               // another `wait-for` was among them
            d.server.waits.list[c.waiting - 1].payload, waiter.payload = waiter.payload, nil
            continue
        }
        DaemonReply(d, waiter.slot, &c, ok)
    }
    return
}

// The programs of `if-shell -b` and `run-shell -b` that ended: their commands run for the client that asked, when it is still there. True when one did.
@(private)
DaemonJobs :: proc(d: ^Daemon) -> (changed: bool) {
    for {
        job, code, output := ServerJobEnded(&d.server) or_break
        defer JobDestroy(&d.server, &job)
        changed = true
        client: ^DaemonClient = d.clients[job.slot] if job.attached else nil
        if client != nil && client.attached && !client.leaving {
            client.ctx.message, client.ctx.copied, client.ctx.shell_output = "", "", false
            if client.control && job.kind == .IF {
                text: string = job.then_text if code == 0 else job.else_text
                if text != "" {
                    ControlRun(d, job.slot, strings.clone(text, context.temp_allocator), 1)
                }
            } else {
                JobComplete(&client.ctx, job, code, output)
            }
            DaemonAfterCommands(d, job.slot)
            continue
        }
        // from the configuration or from a shell that is gone: a failure is told to the next client
        c: CommandContext = {server = &d.server, bindings = &d.bindings}
        for i in 0 ..< d.server.count {
            if d.server.sessions[i].id == job.session_id {
                c.session = d.server.sessions[i]
            }
        }
        if !JobComplete(&c, job, code, output) {
            fmt.sbprintfln(&d.config_errors, "%s", c.message)
        }
        d.quit = d.quit || c.kill_server
    }
    return
}

@(private)
DaemonDraw :: proc(client: ^DaemonClient) {
    if len(client.wire.outbound) > PROTOCOL_BACKLOG_MAX {
        return                                           // it is behind: it is drawn when it has read what it has
    }
    client.dirty = false
    client.drawn_at = Now()
    home: ^Session = client.ctx.home
    tui.TuiClear(&client.screen)
    ClientSeen(&client.ctx)
    SessionDraw(home, &client.screen, client.message, &client.ctx.prompt, &client.ctx.tree, &client.ctx.numbers, &client.ctx.menu, &client.ctx.popup)
    tui.TuiPresent(&client.screen)
    when ODIN_TEST {
        // what the client's terminal will show must be the frame: a difference fails the test that runs the daemon
        if client.mirror != nil {
            differ, x, y, shown, want, mirrored := vt_lib.VtMirrorCompare(client.mirror, &client.screen)
            if mirrored {
                client.mirror_frames += 1
                client.mirror_size = {client.screen.columns, client.screen.rows}
            }
            if mirrored && differ > 0 {
                log.errorf("mux: the bytes sent to a client give another screen: %d cells differ, the first at %d,%d: %q %v, not %q %v", differ, x, y, tui.TuiCharacter(shown), shown.style, tui.TuiCharacter(want), want.style)
            }
        }
    }
    DaemonFlushScreen(client)
    DaemonTitle(client, home)
}

// `set-titles`: the client's terminal gets the title of `set-titles-string` when it changed (OSC 0).
@(private)
DaemonTitle :: proc(client: ^DaemonClient, s: ^Session) {
    if OptionNumber(&s.options, "set-titles") == 0 {
        return
    }
    text: string = FormatExpandTime({s, s.current, -1}, OptionText(&s.options, "set-titles-string"))
    title: [TITLE_MAX]byte
    length: int
    for r in text {
        bytes, size := utf8.encode_rune(r)
        if length + size > len(title) {
            break
        }
        if r >= ' ' && r != 0x7f && !(r >= 0x80 && r < 0xa0) {    // a name with a control character must not end the sequence
            length += copy(title[length:], bytes[:size])
        }
    }
    if string(title[:length]) == string(client.title[:client.title_length]) {
        return
    }
    client.title, client.title_length = title, length
    sequence: string = strings.concatenate({"\e]0;", string(title[:length]), "\a"}, context.temp_allocator)
    WireSend(&client.wire, .OUTPUT, transmute([]byte)sequence)
}

// One round: new connections, what the clients say, what the programs say, the screens. False when the server ends.
DaemonStep :: proc(d: ^Daemon, redraw_all: bool) -> bool {
    for {
        conn, ok := IpcAccept(&d.listener)
        if !ok {
            break
        }
        slot: int = -1
        for client, i in d.clients {
            if client == nil {
                slot = i
                break
            }
        }
        if slot < 0 {
            conn := conn
            IpcClose(&conn)
            break
        }
        d.clients[slot] = new(DaemonClient, d.allocator)
        d.clients[slot].wire = {conn = conn}
    }
    changed: bool = redraw_all
    for client, slot in d.clients {
        if client == nil {
            continue
        }
        WirePoll(&client.wire)
        DaemonWho(d, slot)
        for !client.leaving {
            kind, payload, ok := WireNext(&client.wire)
            if !ok {
                break
            }
            DaemonHandle(d, slot, kind, payload)
            changed = true
        }
    }
    watched: bool = ControlClients(d) > 0
    if watched {
        ControlSync(d)                                   // new panes are named before what they write
    }
    ControlTap(d, watched)
    changed = ServerPump(&d.server) || changed
    ControlDeliver(d)
    DaemonAlerts(d)
    DaemonFocus(d)
    DaemonHooks(d)
    changed = DaemonJobs(d) || changed
    changed = DaemonWaits(d) || changed
    DaemonCheckHomes(d)
    for client, slot in d.clients {
        if client != nil && client.attached && d.server.detach[slot] {
            DaemonLeave(d, slot, fmt.tprintf("[detached (from session %s)]", client.ctx.home.name) if client.ctx.home != nil else "[exited]")
        }
        d.server.detach[slot] = false
    }
    if d.access_seen != d.server.access_serial {
        DaemonAccessUpdate(d)
        changed = true
    }
    DaemonLocks(d)
    changed = DaemonFit(d) || changed
    if ControlClients(d) > 0 {
        ControlSync(d)
    }
    for client, slot in d.clients {
        if client == nil {
            continue
        }
        if client.control && !client.leaving {
            if client.attached && client.ctx.home != nil && len(client.flow.subscriptions) > 0 && time.tick_since(client.flow.checked) >= time.Second {
                client.flow.checked = time.tick_now()
                changes: strings.Builder = strings.builder_make(context.temp_allocator)
                ControlCheck(&client.flow, client.ctx.home, &changes)
                ControlSend(client, strings.to_string(changes))
            }
            ControlFlush(client)
            if client.flow.waiting + len(client.wire.outbound) > CONTROL_BACKLOG_MAX {
                DaemonLeave(d, slot, CONTROL_TOO_FAR)
            }
        }
        if client.attached && !client.leaving && !client.control {
            client.dirty = client.dirty || changed
            if client.message != "" && client.message_until != {} && time.tick_diff(client.message_until, time.tick_now()) >= 0 {
                DaemonSetMessage(d, client, "")
            }
            if PaneNumbersTick(&client.ctx.numbers) {
                client.dirty = true
            }
            if ClientTick(&client.ctx) {
                client.dirty = true
            }
            if PopupPump(&client.ctx, client.ctx.columns, client.ctx.rows) {
                client.dirty = true
            }
            if MouseTick(&client.ctx) {
                client.dirty = true
                DaemonCopy(d, client)
            }
            if client.ctx.home != nil {
                // the option and what the pane's program asks for can change at any time
                wanted: bool = ClientWantsMouse(&client.ctx)
                if wanted != client.mouse {
                    client.mouse = wanted
                    WireSend(&client.wire, .MOUSE_MODE, {u8(wanted)})
                }
            }
            if client.ctx.home != nil {
                interval: int = OptionNumber(&client.ctx.home.options, "status-interval")
                client.dirty = client.dirty || (interval > 0 && Now() - client.drawn_at >= i64(interval))
            }
            if client.dirty && !client.locked {
                DaemonDraw(client)
            }
        }
        WirePoll(&client.wire)
        // gone when the other side is, or when its last words are out (a REPLY is read by a client that then closes)
        if client.wire.dead || (client.leaving && len(client.wire.outbound) == 0) {
            home: ^Session = client.ctx.home if client.attached else nil
            DaemonDrop(d, slot)
            DaemonClientEvent(d, "client-detached", home)
            DaemonUnattached(d, home)
        }
    }
    DaemonPassthrough(d)
    if d.had_session && DaemonDone(d) {
        d.quit = true
    }
    return !d.quit
}

// Runs the server until `kill-server` or the last session ends (or until nobody made a session for a while).
DaemonRun :: proc(d: ^Daemon) {
    started: time.Time = time.now()
    drawn: time.Time = started
    for {
        redraw: bool = time.since(drawn) > DAEMON_PREFIXED_STATUS_MS * time.Millisecond
        if redraw {
            drawn = time.now()
        }
        if !DaemonStep(d, redraw) {
            break
        }
        free_all(context.temp_allocator)
        if !d.had_session && time.since(started) > 20 * time.Second {
            break
        }
        IpcSleep(5)
    }
    // say goodbye to the clients and give the words a moment to leave
    for client, slot in d.clients {
        if client != nil && !client.leaving {
            DaemonLeave(d, slot, "[server exited]")
        }
    }
    for _ in 0 ..< 100 {
        waiting: bool
        for client in d.clients {
            if client != nil && !client.wire.dead {
                WirePoll(&client.wire)
                waiting = waiting || len(client.wire.outbound) > 0
            }
        }
        if !waiting {
            break
        }
        IpcSleep(5)
    }
}

// A server and a client over a real connection, driven by hand (the server runs here, the client's side reads in the same thread).
@(test)
DaemonTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    name: string = fmt.tprintf("test-%d", os.get_pid())
    d: ^Daemon = new(Daemon)
    defer free(d)
    config: string = fmt.tprintf("%s/mux_test_%d.conf", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
    HOOKS :: "set-hook -g session-created 'set -ga @o created,'\n" +
        "set-hook -g client-session-changed 'set -ga @o changed,'\n" +
        "set-hook -g client-attached 'set -ga @o attached,'\n" +
        "set-hook -g client-resized 'set -ga @o resized,'\n" +
        "set-hook -g client-detached 'set -gaF @o \"detached=#{hook_session_name},\"'\n"
    testing.expect(t, os.write_entire_file(config, "set -g base-index 1\n" + HOOKS) == nil)
    defer os.remove(config)
    reason, ok := DaemonInit(d, name, command, 50, config, context.allocator)
    testing.expect(t, ok, reason)
    if !ok {
        return
    }
    defer DaemonDestroy(d)
    second: ^Daemon = new(Daemon)
    defer free(second)
    _, again := DaemonInit(second, name, command, 50, "", context.allocator)
    testing.expect(t, !again)                            // the name is taken

    // a client attaches with a new session
    client: Wire
    conn, connected := IpcConnect(name)
    testing.expect(t, connected)
    client.conn = conn
    defer WireClose(&client)
    size: [4]byte = SizeBytes(60, 10)
    WireSend(&client, .ATTACH, CommandPayload("new-session -s work", {folder = os.temp_dir(context.temp_allocator) or_else "", environ = {"SSH_AUTH_SOCK=/from/client"}}, size[:]))

    // the client's terminal: an emulator that takes what the server sends
    cells: []tui.Cell = make([]tui.Cell, 2 * 80 * 20)
    defer delete(cells)
    replies: [256]byte
    terminal: vt_lib.Vt
    testing.expect(t, vt_lib.VtInit(&terminal, {columns = 60, rows = 10, cells = cells, replies = replies[:]}))

    // runs the server until the client's screen (or what else came) has the text
    seen: strings.Builder = strings.builder_make()
    defer strings.builder_destroy(&seen)
    until :: proc(d: ^Daemon, client: ^Wire, seen: ^strings.Builder, text: string, terminal: ^vt_lib.Vt = nil) -> bool {
        started: time.Time = time.now()
        for time.since(started) < 10 * time.Second {
            DaemonStep(d, false)
            WirePoll(client)
            for {
                kind, payload, has := WireNext(client)
                if !has {
                    break
                }
                if kind == .OUTPUT && terminal != nil {
                    vt_lib.VtWrite(terminal, payload)
                } else if kind == .OUTPUT || kind == .EXIT || kind == .REPLY {
                    strings.write_bytes(seen, payload)
                }
            }
            if terminal != nil {
                for y in 0 ..< terminal.rows {
                    if strings.contains(vt_lib.VtRowText(terminal, y), text) {
                        return true
                    }
                }
            } else if strings.contains(strings.to_string(seen^), text) {
                return true
            }
            thread.yield()
            IpcSleep(2)
        }
        return false
    }
    testing.expect(t, until(d, &client, &seen, "[work] ", &terminal))
    testing.expect_value(t, d.server.count, 1)
    testing.expect_value(t, d.server.sessions[0].numbers[0], 1)       // the configuration ran before the session was made
    testing.expect_value(t, d.server.sessions[0].columns, 60)
    testing.expect_value(t, d.server.sessions[0].rows, 9)           // less the status line
    // the client's folder and what `update-environment` names are the session's
    testing.expect(t, d.server.sessions[0].folder != "")
    testing.expect_value(t, d.server.sessions[0].windows[0].panes[0].folder, d.server.sessions[0].folder)
    found: int = EnvironmentFind(&d.server.sessions[0].environment, "SSH_AUTH_SOCK")
    testing.expect(t, found >= 0 && d.server.sessions[0].environment.variables[found].value == "/from/client")

    // lock: the client gets the command of the session, nothing is drawn until it says the command ended, then everything is
    locked :: proc(d: ^Daemon, client: ^Wire, command: string) -> bool {
        started: time.Time = time.now()
        for time.since(started) < 10 * time.Second {
            DaemonStep(d, false)
            WirePoll(client)
            for {
                kind, payload, has := WireNext(client)
                if !has {
                    break
                }
                if kind == .LOCK {
                    return string(payload) == command
                }
            }
            IpcSleep(2)
        }
        return false
    }
    CommandContextRun :: proc(d: ^Daemon, text: string) -> bool {
        c: CommandContext = {server = &d.server, bindings = &d.bindings, session = d.server.sessions[0], window = d.server.sessions[0].current, slot = SERVER_CLIENTS_MAX - 1}   // a shell, not the client in slot 0
        return CommandRunText(&c, text)
    }
    testing.expect(t, CommandContextRun(d, "set -g lock-command 'my lock'") && CommandContextRun(d, "lock-server"))
    testing.expect(t, locked(d, &client, "my lock"))
    EventSend(&client, tui.Key{code = .CHARACTER, character = 'x'})    // typed at a locked terminal: not for the program
    WireSend(&client, .UNLOCK, nil)
    vt_lib.VtWrite(&terminal, transmute([]byte)string("\e[2J"))
    testing.expect(t, until(d, &client, &seen, "[work] ", &terminal))
    // nobody types: the session locks by itself
    testing.expect(t, CommandContextRun(d, "set -g lock-after-time 1"))
    testing.expect(t, locked(d, &client, "my lock"))
    testing.expect(t, CommandContextRun(d, "set -g lock-after-time 0"))
    WireSend(&client, .UNLOCK, nil)
    testing.expect(t, !CommandContextRun(d, "lock-client -t client-99"))

    // keys reach the program
    for r in "echo mux$((1))\r" {
        EventSend(&client, tui.Key{code = .ENTER} if r == '\r' else tui.Key{code = .CHARACTER, character = r})
    }
    testing.expect(t, until(d, &client, &seen, "echo mux", &terminal))

    // `allow-passthrough`: what a program wraps for the terminal reaches the client as it was (the ConPTY of Windows 10 does not hand it on, so the pane is written to)
    testing.expect(t, CommandContextRun(d, "set -g allow-passthrough on"))
    DaemonStep(d, false)
    shown: ^Window = d.server.sessions[0].current
    vt_lib.VtWrite(&shown.panes[shown.active].vt, transmute([]byte)string("\x1bPtmux;\x1b\x1b]1337;pass\x07\x1b\\"))
    strings.builder_reset(&seen)
    testing.expect(t, until(d, &client, &seen, "\x1b]1337;pass\x07\x1b8"))
    testing.expect_value(t, shown.panes[shown.active].vt.passthrough_length, 0)

    // a size change reaches the windows
    EventSend(&client, tui.Resize{80, 20})
    started: time.Time = time.now()
    for d.server.sessions[0].rows != 19 && time.since(started) < 10 * time.Second {
        DaemonStep(d, false)
        WirePoll(&client)
        IpcSleep(2)
    }
    testing.expect_value(t, d.server.sessions[0].rows, 19)

    // smaller again: the client's screen is drawn anew at 40 x 8, and the bytes sent for it still give the frame (checked in DaemonDraw)
    attached: ^DaemonClient
    for slot_client in d.clients {
        if slot_client != nil && slot_client.attached && !slot_client.control {
            attached = slot_client
        }
    }
    testing.expect(t, attached != nil && attached.mirror_frames > 0)
    // the kernel named the client's user: the server's own, so it came in through the access list and is no guest (`server-access`)
    testing.expect(t, attached != nil && attached.admitted && attached.peer.known && !attached.guest && !attached.ctx.read_only)
    EventSend(&client, tui.Resize{40, 8})
    started = time.now()
    for (d.server.sessions[0].rows != 7 || attached == nil || attached.mirror_size != {40, 8}) && time.since(started) < 10 * time.Second {
        DaemonStep(d, false)
        WirePoll(&client)
        IpcSleep(2)
    }
    testing.expect_value(t, d.server.sessions[0].rows, 7)
    testing.expect(t, attached != nil && attached.mirror_size == {40, 8}, "a frame at 40 x 8 was compared")

    // a command from outside
    other: Wire
    conn, connected = IpcConnect(name)
    testing.expect(t, connected)
    other.conn = conn
    defer WireClose(&other)
    reply: strings.Builder = strings.builder_make()
    defer strings.builder_destroy(&reply)
    WireSend(&other, .COMMAND, CommandPayload("list-sessions -F '#{session_name}:#{session_attached}'"))
    testing.expect(t, until(d, &other, &reply, "work:1"))      // `until` also writes what `other` still has to send
    // the attached client as `list-clients` shows it, and the path another user would give `mux -S`
    testing.expect(t, d.server.socket_path != "" && strings.has_suffix(d.server.socket_path, name), d.server.socket_path)
    strings.builder_reset(&reply)
    WireSend(&other, .COMMAND, CommandPayload("list-clients"))
    testing.expect(t, until(d, &other, &reply, "(attached,focused,UTF-8)"), strings.to_string(reply))
    testing.expect(t, !strings.contains(strings.to_string(reply), "[user "), "the server's own user is not named")
    strings.builder_reset(&reply)
    WireSend(&other, .COMMAND, CommandPayload("display -p '#{socket_path}'"))
    testing.expect(t, until(d, &other, &reply, d.server.socket_path), strings.to_string(reply))

    // `set -g mouse on` from a shell reaches the client's terminal; its wheel scrolls back into copy mode
    WireSend(&other, .COMMAND, CommandPayload("set -g mouse on"))
    mouse_on: bool
    started = time.now()
    for !mouse_on && time.since(started) < 10 * time.Second {
        DaemonStep(d, false)
        WirePoll(&other)
        WirePoll(&client)
        for {
            kind, payload, has := WireNext(&client)
            if !has {
                break
            }
            mouse_on = mouse_on || (kind == .MOUSE_MODE && len(payload) == 1 && payload[0] == 1)
        }
        IpcSleep(2)
    }
    testing.expect(t, mouse_on)
    // a history to scroll through: 300 numbered lines (more than the 50 the test daemon keeps), written into the pane as a program would print them
    pane: ^Pane = WindowActive(d.server.sessions[0].current)
    for line in 1 ..= 300 {
        // every fourth one with a cluster, a wide character and a link, so any page of the history shows some
        if line % 4 == 0 {
            vt_lib.VtWrite(&pane.vt, transmute([]byte)fmt.tprintf("history %d 字 🇱🇻 \x1b]8;;https://example.com/mux\x1b\\link\x1b]8;;\x1b\\\r\n", line))
        } else {
            vt_lib.VtWrite(&pane.vt, transmute([]byte)fmt.tprintf("history line %d\r\n", line))
        }
    }
    // and the screen under it holds what goes through the cluster and link tables: wide characters, a flag, an emoji with a skin tone, a combining mark, a link
    vt_lib.VtWrite(&pane.vt, transmute([]byte)string("wide 漢字 flag 🇱🇻 tone 👍🏽 e\u0301\r\n\x1b]8;;https://example.com/mux\x1b\\link\x1b]8;;\x1b\\ \x1b[1;31mred\x1b[0m\r\n"))
    // drawn at once, before copy mode (the wheel scrolls back at once) and before a pump (ConPTY may repaint the pane over what was written into its Vt):
    // the client's frame has them, and the mirror compared it
    if attached != nil {
        before_lines: int = attached.mirror_frames
        DaemonDraw(attached)
        clustered, linked, wide: int
        for cell in attached.screen.front[:attached.screen.columns * attached.screen.rows] {
            clustered += 1 if cell.cluster != 0 else 0
            linked += 1 if tui.TuiLinkOf(&attached.screen, cell) == "https://example.com/mux" else 0
            wide += 1 if cell.part == .HEAD else 0
        }
        testing.expectf(t, attached.mirror_frames > before_lines && clustered >= 3 && linked >= 4 && linked % 4 == 0 && wide >= 4, "frame with clusters %d, link cells %d, wide %d", clustered, linked, wide)
    }
    before_copy: int = attached.mirror_frames if attached != nil else 0
    EventSend(&client, tui.Mouse{kind = .WHEEL_UP, x = 3, y = 2})
    started = time.now()
    // until the pane is in copy mode and a frame of it went to the client (compared by the mirror: the history drawing path)
    for (pane.copy == nil || attached == nil || attached.mirror_frames <= before_copy || attached.dirty) && time.since(started) < 10 * time.Second {
        DaemonStep(d, false)
        WirePoll(&client)
        IpcSleep(2)
    }
    testing.expect(t, pane.copy != nil)
    testing.expect(t, attached != nil && attached.mirror_frames > before_copy, "a frame in copy mode was compared")
    // three pages back into the history: the lines drawn from it are compared too
    if pane.copy != nil {
        testing.expectf(t, pane.copy.history >= d.server.history_lines, "the history is full (%d lines kept): %d", d.server.history_lines, pane.copy.history)
        top: int = pane.copy.top
        for _ in 0 ..< 3 {
            EventSend(&client, tui.Key{code = .PAGE_UP})
        }
        before_pages: int = attached.mirror_frames
        started = time.now()
        for (pane.copy == nil || pane.copy.top > top - 3 * 5 || attached.mirror_frames <= before_pages || attached.dirty) && time.since(started) < 10 * time.Second {
            DaemonStep(d, false)
            WirePoll(&client)
            IpcSleep(2)
        }
        testing.expectf(t, pane.copy != nil && pane.copy.top <= top - 3 * 5, "three pages up from line %d: at %d", top, pane.copy.top if pane.copy != nil else -1)
        testing.expect(t, attached.mirror_frames > before_pages, "a frame of the history was compared")
        // and it was drawn from the history with what the cluster and link tables hold (`VtDrawRow`)
        clustered, linked: int
        for cell in attached.screen.front[:attached.screen.columns * attached.screen.rows] {
            clustered += 1 if cell.cluster != 0 else 0
            linked += 1 if tui.TuiLinkOf(&attached.screen, cell) == "https://example.com/mux" else 0
        }
        testing.expectf(t, clustered >= 1 && linked >= 4 && linked % 4 == 0, "history page with clusters %d, link cells %d", clustered, linked)
    }
    EventSend(&client, tui.Key{code = .CHARACTER, character = 'q'})

    // a menu and a popup over the pane: their frames are drawn over the panes and compared by the mirror like any other (`MenuDraw`, `PopupDraw`).
    // The text is looked for in the client's frame (the test's own terminal stayed 60 x 10 when the client became 40 x 8); a command run here on the
    // client's context marks nothing to draw, so the step does.
    shownWith :: proc(d: ^Daemon, client: ^Wire, attached: ^DaemonClient, text: string, frames: int) -> bool {
        attached.dirty = true
        started: time.Time = time.now()
        // the popup's program (cmd /k) has to start first: 10 s was not enough on a slow computer under load, a pass returns at once
        for time.since(started) < 30 * time.Second {
            DaemonStep(d, false)
            WirePoll(client)
            if attached.mirror_frames > frames && !attached.dirty {
                line: strings.Builder = strings.builder_make(context.temp_allocator)
                for cell in attached.screen.front[:attached.screen.columns * attached.screen.rows] {
                    strings.write_rune(&line, cell.character)
                }
                if strings.contains(strings.to_string(line), text) {
                    return true
                }
                attached.dirty = true                    // a pump may be needed first (the popup's program): draw again
            }
            IpcSleep(2)
        }
        return false
    }
    if attached != nil {
        // the `q` above is still on its way: a menu open before it arrives takes it and closes
        started = time.now()
        for pane.copy != nil && time.since(started) < 10 * time.Second {
            DaemonStep(d, false)
            WirePoll(&client)
            IpcSleep(2)
        }
        testing.expect(t, pane.copy == nil, "q leaves copy mode")
        before_menu: int = attached.mirror_frames
        testing.expect(t, CommandRunText(&attached.ctx, "display-menu -T Pick -x 0 -y 0 Alpha a 'display-message alpha' '' Beta b 'display-message beta'"), attached.ctx.message)
        testing.expect(t, shownWith(d, &client, attached, "Alpha", before_menu), "a frame with the menu was compared")
        testing.expect(t, attached.ctx.menu.open)
        EventSend(&client, tui.Key{code = .ESCAPE})
        started = time.now()
        for attached.ctx.menu.open && time.since(started) < 10 * time.Second {
            DaemonStep(d, false)
            WirePoll(&client)
            IpcSleep(2)
        }
        testing.expect(t, !attached.ctx.menu.open, "Escape closes the menu")

        when ODIN_OS == .Windows {
            POPPED :: "display-popup -T Pop -w 38 -h 7 'cmd /k echo popped'"          // tall enough that the prompt, which wraps in a deep folder, leaves "popped" on screen
        } else {
            POPPED :: "display-popup -T Pop -w 30 -h 5 'echo popped; sleep 30'"
        }
        before_popup: int = attached.mirror_frames
        testing.expect(t, CommandRunText(&attached.ctx, POPPED), attached.ctx.message)
        testing.expect(t, shownWith(d, &client, attached, "popped", before_popup), "a frame with the popup was compared")
        testing.expect(t, attached.ctx.popup.pane != nil)
        testing.expect(t, CommandRunText(&attached.ctx, "display-popup -C"), attached.ctx.message)
        testing.expect(t, attached.ctx.popup.pane == nil, "-C closes the popup")
    }

    // the prefix and `d` detach, the session stays
    EventSend(&client, tui.Key{code = .CHARACTER, character = 'b', modifiers = {.CTRL}})
    EventSend(&client, tui.Key{code = .CHARACTER, character = 'd'})
    testing.expect(t, until(d, &client, &seen, "[detached (from session work)]"))
    testing.expect_value(t, d.server.count, 1)
    testing.expect(t, !d.quit)
    // the hooks of the configuration saw the client come, change its size and leave
    testing.expect_value(t, OptionText(&d.server.global, "@o"), "created,changed,resized,resized,detached=work,")

    // `server-access`: a list without the server's own user turns every client away. The kernel names who connects, so this is as near to another user as a
    // test of one user gets: the client that is in is sent away, a new one is refused; with the list back a new one is let in again
    kept: [ACCESS_MAX]AccessEntry = d.server.access
    kept_count: int = d.server.access_count
    d.server.access_count = 0
    d.server.access_serial += 1
    strings.builder_reset(&reply)
    testing.expect(t, until(d, &other, &reply, ACCESS_REFUSED), strings.to_string(reply))
    refused: Wire
    conn, connected = IpcConnect(name)
    testing.expect(t, connected)
    refused.conn = conn
    answer: strings.Builder = strings.builder_make(context.temp_allocator)
    WireSend(&refused, .COMMAND, CommandPayload("list-sessions"))
    testing.expect(t, until(d, &refused, &answer, ACCESS_REFUSED), strings.to_string(answer))
    WireClose(&refused)
    d.server.access, d.server.access_count = kept, kept_count
    d.server.access_serial += 1
    WireClose(&other)
    other = {}
    conn, connected = IpcConnect(name)
    testing.expect(t, connected)
    other.conn = conn
    strings.builder_reset(&reply)
    WireSend(&other, .COMMAND, CommandPayload("server-access -l"))
    testing.expect(t, until(d, &other, &reply, "(U,W)"), strings.to_string(reply))

    strings.builder_reset(&reply)
    WireSend(&other, .COMMAND, CommandPayload("kill-server"))
    started = time.now()
    for DaemonStep(d, false) && time.since(started) < 5 * time.Second {
        WirePoll(&other)
        IpcSleep(2)
    }
    testing.expect(t, d.quit)
}

// `exit-empty`, `exit-unattached`, `destroy-unattached`.
@(test)
DaemonLifetimeTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    d: ^Daemon = new(Daemon)
    defer free(d)
    ServerInit(&d.server, context.allocator)
    d.server.command, d.server.history_lines = command, 10
    defer ServerDestroy(&d.server)
    c: CommandContext = {server = &d.server}
    testing.expect(t, DaemonDone(d), "no sessions")
    testing.expect(t, CommandRunText(&c, "set -s exit-empty off"), c.message)
    testing.expect(t, !DaemonDone(d))
    testing.expect(t, CommandRunText(&c, "new-session -d -s a ; new-session -d -s b"), c.message)
    testing.expect(t, !DaemonDone(d))
    testing.expect(t, CommandRunText(&c, "set -s exit-unattached on"), c.message)
    testing.expect(t, DaemonDone(d), "no client")

    DaemonUnattached(d, d.server.sessions[0])
    testing.expect_value(t, d.server.count, 2)
    testing.expect(t, CommandRunText(&c, "set -g destroy-unattached on"), c.message)
    d.server.client_homes[0] = d.server.sessions[0]
    DaemonUnattached(d, d.server.sessions[0])                       // another client still looks at it
    testing.expect_value(t, d.server.count, 2)
    d.server.client_homes[0] = nil
    DaemonUnattached(d, d.server.sessions[0])
    testing.expect_value(t, d.server.count, 1)
}
