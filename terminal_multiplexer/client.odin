package mux

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import tui "../terminal_ui"

// A client: it gives its terminal to a `tui`, sends the server what is typed and writes what the server sends.

@(private = "file")
ClientWire :: struct {
    wire: Wire,
    cells: [2 * 500 * 200]tui.Cell,                      // `tui` wants a screen; the client draws nothing of its own
    output: [4 * 1024]byte,
    events: [256]tui.Event,
    paste: [8192]byte,
    clusters: [1]tui.Cluster,
    links: [1]tui.Link,
}

// Connects to the server `name`; with `spawn` one is started when there is none (this program with `server_arguments`).
ClientConnect :: proc(name: string, spawn: bool, server_arguments: []string) -> (conn: IpcConn, ok: bool) {
    conn, ok = IpcConnect(name)
    if ok || !spawn {
        return
    }
    if !IpcSpawnDetached(server_arguments) {
        return {}, false
    }
    started: time.Time = time.now()
    for time.since(started) < 5 * time.Second {
        IpcSleep(20)
        if conn, ok = IpcConnect(name); ok {
            return
        }
    }
    return {}, false
}

// This program's folder and environment (temp memory).
ClientSelf :: proc() -> ClientInfo {
    folder: string = os.get_working_directory(context.temp_allocator) or_else ""
    environ, error := os.environ(context.temp_allocator)
    return {folder = folder, environ = environ if error == nil else nil}
}

// Does a command of `text` read the standard input of who types it (`load-buffer -`)?
CommandReadsInput :: proc(text: string) -> bool {
    words: [COMMAND_WORDS_MAX]string
    bytes: []byte = make([]byte, len(text) + 1024, context.temp_allocator)
    commands: [COMMANDS_MAX]CommandRange
    count, _, _, ok := CommandSplit(text, words[:], bytes, commands[:])
    for i in 0 ..< (count if ok else 0) {
        command: []string = words[commands[i].first:commands[i].first + commands[i].count]
        if len(command) > 1 && (command[0] == "load-buffer" || command[0] == "loadb") && command[len(command) - 1] == "-" {
            return true
        }
    }
    return false
}

// Runs one command on the server and returns its answer (temp memory). `input` is what it reads when `CommandReadsInput` says so.
ClientCommand :: proc(conn: IpcConn, text: string, input: string = "") -> (answer: string, ok: bool) {
    w: Wire = {conn = conn}
    defer WireClose(&w)
    self: ClientInfo = ClientSelf()
    self.input = input
    WireSend(&w, .COMMAND, CommandPayload(text, self))
    started: time.Time = time.now()
    waiting: bool                                        // `wait-for`: there is no time limit then
    for waiting || time.since(started) < 10 * time.Second {
        WirePoll(&w)
        kind, payload, has := WireNext(&w)
        waiting = waiting || (has && kind == .WAITING)
        if has && kind == .REPLY && len(payload) > 0 {
            if len(payload) == 1 || payload[0] == 2 {
                return string(payload[1:]), payload[0] != 0
            }
            return strings.concatenate({string(payload[1:]), "\n"}, context.temp_allocator), payload[0] != 0
        }
        if w.dead {
            break
        }
        IpcSleep(10 if waiting else 2)
    }
    if waiting {
        return "", true                                  // the server ended: tmux lets who waits go
    }
    return "the server does not answer\n", false
}

// Attaches the terminal: `command` (new-session, attach-session) runs for this client. Returns the message the client ends with.
ClientAttach :: proc(conn: IpcConn, command: string) -> (message: string, ok: bool) {
    c: ^ClientWire = new(ClientWire)
    defer free(c)
    c.wire.conn = conn
    defer WireClose(&c.wire)
    native: tui.NativeBackend
    screen: tui.Tui
    config: tui.TuiConfig = {
        backend = tui.TuiNativeBackend(&native),
        options = tui.OPTIONS_DEFAULT + {.FOCUS} - {.MOUSE},
        cells = c.cells[:],
        output = c.output[:],
        events = c.events[:],
        paste = c.paste[:],
        clusters = c.clusters[:],
        links = c.links[:],
    }
    reason, opened := tui.TuiInit(&screen, config)
    if !opened {
        return fmt.tprintf("cannot start: %s", reason), false
    }
    defer tui.TuiClose(&screen)
    if screen.legacy {
        return "this console does not know escape sequences: a newer terminal is needed", false
    }
    size: [4]byte = SizeBytes(screen.columns, screen.rows)
    WireSend(&c.wire, .ATTACH, CommandPayload(command, ClientSelf(), size[:]))
    for {
        tui.TuiPoll(&screen, 5)
        for {
            event, has := tui.TuiNextEvent(&screen)
            if !has {
                break
            }
            EventSend(&c.wire, event)
        }
        WirePoll(&c.wire)
        for {
            kind, data, has := WireNext(&c.wire)
            if !has {
                break
            }
            #partial switch kind {
            case .OUTPUT:
                screen.backend.write(screen.backend.state, data)
            case .MOUSE_MODE:
                if len(data) == 1 {
                    tui.TuiMouse(&screen, data[0] != 0)
                }
            case .LOCK:
                // the terminal is given back as it was, the command has it, then it is taken again and the server draws anew
                command: cstring = strings.clone_to_cstring(string(data), context.temp_allocator)
                tui.TuiClose(&screen)
                libc.system(command)
                reason, opened = tui.TuiInit(&screen, config)
                if !opened {
                    return fmt.tprintf("cannot take the terminal back: %s", reason), false
                }
                EventSend(&c.wire, tui.Resize{screen.columns, screen.rows})
                WireSend(&c.wire, .UNLOCK, nil)
            case .SUSPEND:
                // returns when the shell continues the program (at once on Windows, which has no job control); the next poll takes the terminal back
                tui.TuiSuspend(&screen)
                WireSend(&c.wire, .UNLOCK, nil)
            case .EXIT:
                return fmt.tprintf("%s", string(data)), true
            }
        }
        if c.wire.dead {
            return "[lost server]", false
        }
        free_all(context.temp_allocator)
    }
}
