package mux

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"

// The client of control mode (`control.odin`): lines of standard input go to the server, what comes back is written as it is.

@(private = "file")
ControlInput :: struct {
    mutex: sync.Mutex,
    data: [dynamic]byte,                                 // read and not sent yet
    ended: bool,
}

// Standard input is read by a thread of its own, since a pipe or a console cannot be asked whether it has something in the same way everywhere. The thread
// stays in its last read until the program ends.
@(private = "file")
ControlRead :: proc(data: rawptr) {
    input: ^ControlInput = cast(^ControlInput)data
    buffer: [4096]byte
    for {
        count, error := os.read(os.stdin, buffer[:])
        sync.mutex_lock(&input.mutex)
        if count <= 0 || error != nil {
            input.ended = true
            sync.mutex_unlock(&input.mutex)
            return
        }
        append(&input.data, ..buffer[:count])
        sync.mutex_unlock(&input.mutex)
    }
}

// What `-CC` puts around it all, so that a terminal program sees where it starts and ends (tmux's).
@(private = "file")
CONTROL_OPENING :: "\eP1000p"
@(private = "file")
CONTROL_CLOSING :: "\e\\"

@(private = "file")
ControlWrite :: proc(text: string) {
    rest: []byte = transmute([]byte)text
    for len(rest) > 0 {
        written, error := os.write(os.stdout, rest)
        if written <= 0 || error != nil {
            return
        }
        rest = rest[written:]
    }
}

// The answer of a command that attaches nothing (`mux -C ls`): one block, then `%exit`.
ControlPrint :: proc(answer: string, ok: bool, application: bool) {
    now: i64 = Now()
    end: string = "" if answer == "" || strings.has_suffix(answer, "\n") else "\n"
    ControlWrite(fmt.tprintf("%s%%begin %d 1 0\n%s%s%%%s %d 1 0\n%%exit\n%s", CONTROL_OPENING if application else "", now, answer, end,
        "end" if ok else "error", now, CONTROL_CLOSING if application else ""))
}

// Attaches as a control client with `command` (new-session, attach-session) and runs until the server lets go. False when the server was lost.
ClientControl :: proc(conn: IpcConn, command: string, application: bool) -> (ok: bool) {
    w: Wire = {conn = conn}
    defer WireClose(&w)
    size: [4]byte = SizeBytes(CONTROL_COLUMNS, CONTROL_ROWS)
    WireSend(&w, .CONTROL, CommandPayload(command, ClientSelf(), size[:]))
    input: ^ControlInput = new(ControlInput)             // the reading thread outlives this call
    thread.create_and_start_with_data(input, ControlRead)
    if application {
        echo: ControlEcho = ControlEchoOff()
        defer ControlEchoRestore(echo)
        ControlWrite(CONTROL_OPENING)
        defer ControlWrite(CONTROL_CLOSING)
        return ControlLoop(&w, input)
    }
    return ControlLoop(&w, input)
}

@(private = "file")
ControlLoop :: proc(w: ^Wire, input: ^ControlInput) -> bool {
    lines: [dynamic]byte
    defer delete(lines)
    closed: bool                                         // the empty line that ends the input was sent
    for {
        sync.mutex_lock(&input.mutex)
        append(&lines, ..input.data[:])
        clear(&input.data)
        ended: bool = input.ended
        sync.mutex_unlock(&input.mutex)
        taken: int
        for {
            end: int = strings.index_byte(string(lines[taken:]), '\n')
            if end < 0 {
                break
            }
            line: string = strings.trim_suffix(string(lines[taken:taken + end]), "\r")
            WireSend(w, .LINE, transmute([]byte)line[:min(len(line), PROTOCOL_PAYLOAD_MAX)])
            taken += end + 1
        }
        remove_range(&lines, 0, taken)
        if ended && !closed {
            closed = true
            if len(lines) > 0 {
                WireSend(w, .LINE, lines[:min(len(lines), PROTOCOL_PAYLOAD_MAX)])
                clear(&lines)
            }
            WireSend(w, .LINE, nil)
        }
        WirePoll(w)
        idle: bool = true
        for {
            kind, data, has := WireNext(w)
            if !has {
                break
            }
            idle = false
            #partial switch kind {
            case .OUTPUT:
                ControlWrite(string(data))
            case .EXIT:
                ControlWrite(fmt.tprintf("%%exit %s\n", string(data)) if len(data) > 0 else "%exit\n")
                return true
            }
        }
        if w.dead {
            ControlWrite("%exit\n")
            return false
        }
        free_all(context.temp_allocator)
        if idle {
            IpcSleep(5)
        }
    }
}
