package mux

import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// What a client and the server say to each other: frames of one byte of kind, four bytes of length (little endian) and the payload. The client sends keys, pastes,
// focus and size changes (not terminal bytes: the client's own `tui` reads its terminal), the server sends what to write on the terminal.

PROTOCOL_VERSION :: 7                                    // the first byte of ATTACH and COMMAND: a server left running by an older build says so
PROTOCOL_MISMATCH :: "the server was started by another version of mux: end it (kill the mux process) and start again"
PROTOCOL_PAYLOAD_MAX :: 1 << 20
INPUT_MAX :: PROTOCOL_PAYLOAD_MAX / 2                    // of the standard input of a command, the rest is dropped
PROTOCOL_BACKLOG_MAX :: 4 << 20                          // a client that does not read this much is not drawn for until it does

MessageKind :: enum u8 {
    ATTACH,                                              // version u8, columns u16, rows u16, the client, a command line (new-session, attach-session)
    COMMAND,                                             // version u8, the client, a command line, answered with REPLY
    KEY,                                                 // code u8, modifiers u8, character u32
    PASTE,                                               // the text
    FOCUS,                                               // gained u8
    RESIZE,                                              // columns u16, rows u16
    OUTPUT,                                              // bytes for the terminal
    EXIT,                                                // the client ends: a message to print
    REPLY,                                               // ok u8, the answer
    MOUSE,                                               // kind u8, button u8, modifiers u8, x u16, y u16
    MOUSE_MODE,                                          // on u8: the client's terminal reports the mouse (`set -g mouse`)
    WAITING,                                             // server: the command is held up by a `wait-for`, its reply comes when that is over
    LOCK,                                                // server: run this command on your terminal (`lock-command`)
    UNLOCK,                                              // client: it ended, the terminal is yours again
    SUSPEND,                                             // server: stop until the shell continues you, then UNLOCK
    CONTROL,                                             // as ATTACH, for a control client (`control.odin`): what it gets is text in OUTPUT
    LINE,                                                // a line of a control client, empty: it leaves
}

// A connection with what waits to be read and written.
Wire :: struct {
    conn: IpcConn,
    inbound: [dynamic]byte,
    outbound: [dynamic]byte,
    dead: bool,                                          // the other side is gone or said something that is not the protocol
}

WireClose :: proc(w: ^Wire) {
    IpcClose(&w.conn)
    delete(w.inbound)
    delete(w.outbound)
    w^ = {dead = true}
}

WireSend :: proc(w: ^Wire, kind: MessageKind, payload: []byte) {
    length: u32 = u32(len(payload))
    append(&w.outbound, u8(kind), u8(length), u8(length >> 8), u8(length >> 16), u8(length >> 24))
    append(&w.outbound, ..payload)
}

// Writes what fits and reads what is there.
WirePoll :: proc(w: ^Wire) {
    if w.dead {
        return
    }
    for len(w.outbound) > 0 {
        written, ok := IpcWrite(&w.conn, w.outbound[:])
        if !ok {
            w.dead = true
            return
        }
        if written == 0 {
            break
        }
        remove_range(&w.outbound, 0, written)
    }
    buffer: [16 * 1024]byte
    for len(w.inbound) < PROTOCOL_PAYLOAD_MAX {
        got, ok := IpcRead(&w.conn, buffer[:])
        if !ok {
            w.dead = true                                // what arrived before is still read by WireNext
            return
        }
        if got == 0 {
            return
        }
        append(&w.inbound, ..buffer[:got])
    }
}

// The next whole frame; the payload is in temp memory.
WireNext :: proc(w: ^Wire) -> (kind: MessageKind, payload: []byte, ok: bool) {
    if len(w.inbound) < 5 {
        return
    }
    length: int = int(u32(w.inbound[1]) | u32(w.inbound[2]) << 8 | u32(w.inbound[3]) << 16 | u32(w.inbound[4]) << 24)
    if w.inbound[0] > u8(max(MessageKind)) || length > PROTOCOL_PAYLOAD_MAX {
        w.dead = true
        clear(&w.inbound)
        return
    }
    if len(w.inbound) < 5 + length {
        return
    }
    kind = MessageKind(w.inbound[0])
    payload = make([]byte, length, context.temp_allocator)
    copy(payload, w.inbound[5:5 + length])
    remove_range(&w.inbound, 0, 5 + length)
    return kind, payload, true
}

// What the server has to know of a client to run its commands.
ClientInfo :: struct {
    folder: string,                                      // its working folder
    environ: []string,                                   // its environment, "NAME=value"
    input: string,                                       // its standard input, when the command reads it (`load-buffer -`)
}

// The payload of ATTACH (with the size) or COMMAND, in temp memory: version, size, folder (length u16), standard input (length u32), environment (length u32, entries ended by a zero), command.
CommandPayload :: proc(text: string, client: ClientInfo = {}, size: []byte = nil) -> []byte {
    payload: [dynamic]byte = make([dynamic]byte, context.temp_allocator)
    append(&payload, PROTOCOL_VERSION)
    append(&payload, ..size)
    folder: string = client.folder[:min(len(client.folder), 0xffff)]
    append(&payload, u8(len(folder)), u8(len(folder) >> 8))
    append(&payload, folder)
    input: string = client.input[:min(len(client.input), INPUT_MAX)]
    for i in 0 ..< 4 {
        append(&payload, u8(u32(len(input)) >> uint(8 * i)))
    }
    append(&payload, input)
    start: int = len(payload)
    append(&payload, 0, 0, 0, 0)
    for entry in client.environ {
        if len(payload) + len(entry) + len(text) + 1 > PROTOCOL_PAYLOAD_MAX {
            break
        }
        append(&payload, entry)
        append(&payload, 0)
    }
    length: u32 = u32(len(payload) - start - 4)
    for i in 0 ..< 4 {
        payload[start + i] = u8(length >> uint(8 * i))
    }
    append(&payload, text)
    return payload[:]
}

// What follows the version (and the size): views into `data` and a list in temp memory.
PayloadRead :: proc(data: []byte) -> (client: ClientInfo, text: string, ok: bool) {
    if len(data) < 2 {
        return
    }
    folder: int = int(data[0]) | int(data[1]) << 8
    rest: []byte = data[2:]
    if folder + 8 > len(rest) {
        return
    }
    client.folder = string(rest[:folder])
    rest = rest[folder:]
    input: int = int(u32(rest[0]) | u32(rest[1]) << 8 | u32(rest[2]) << 16 | u32(rest[3]) << 24)
    if input < 0 || input > len(rest) - 8 {
        return
    }
    client.input = string(rest[4:4 + input])
    rest = rest[4 + input:]
    length: int = int(u32(rest[0]) | u32(rest[1]) << 8 | u32(rest[2]) << 16 | u32(rest[3]) << 24)
    rest = rest[4:]
    if length < 0 || length > len(rest) {
        return
    }
    entries: [dynamic]string = make([dynamic]string, context.temp_allocator)
    block: string = string(rest[:length])
    for entry in strings.split_iterator(&block, "\x00") {
        append(&entries, entry)
    }
    client.environ = entries[:]
    return client, string(rest[length:]), true
}

// An event of the client's terminal as a frame; false when it was not sent.
EventSend :: proc(w: ^Wire, event: tui.Event) -> bool {
    switch e in event {
    case tui.Key:
        character: u32 = u32(e.character)
        data: [6]byte = {u8(e.code), transmute(u8)e.modifiers, u8(character), u8(character >> 8), u8(character >> 16), u8(character >> 24)}
        WireSend(w, .KEY, data[:])
    case tui.Paste:
        WireSend(w, .PASTE, transmute([]byte)e.text)
    case tui.Focus:
        data: [1]byte = {u8(e.gained)}
        WireSend(w, .FOCUS, data[:])
    case tui.Resize:
        data: [4]byte = SizeBytes(e.columns, e.rows)
        WireSend(w, .RESIZE, data[:])
    case tui.Mouse:
        data: [7]byte = {u8(e.kind), u8(e.button), transmute(u8)e.modifiers, u8(e.x), u8(e.x >> 8), u8(e.y), u8(e.y >> 8)}
        WireSend(w, .MOUSE, data[:])
    }
    return true
}

EventDecode :: proc(kind: MessageKind, payload: []byte) -> (event: tui.Event, ok: bool) {
    #partial switch kind {
    case .KEY:
        if len(payload) == 6 && payload[0] <= u8(max(tui.KeyCode)) {
            character: u32 = u32(payload[2]) | u32(payload[3]) << 8 | u32(payload[4]) << 16 | u32(payload[5]) << 24
            return tui.Key{code = tui.KeyCode(payload[0]), character = rune(character), modifiers = transmute(tui.Modifiers)payload[1]}, true
        }
    case .PASTE:
        return tui.Paste{text = string(payload)}, true
    case .FOCUS:
        if len(payload) == 1 {
            return tui.Focus{payload[0] != 0}, true
        }
    case .MOUSE:
        if len(payload) == 7 && payload[0] <= u8(max(tui.MouseKind)) && payload[1] <= u8(max(tui.MouseButton)) {
            mouse: tui.Mouse = {kind = tui.MouseKind(payload[0]), button = tui.MouseButton(payload[1]), modifiers = transmute(tui.Modifiers)payload[2]}
            mouse.x, mouse.y = int(payload[3]) | int(payload[4]) << 8, int(payload[5]) | int(payload[6]) << 8
            return mouse, true
        }
    case .RESIZE:
        if len(payload) == 4 {
            columns, rows := SizeFrom(payload)
            return tui.Resize{columns, rows}, true
        }
    }
    return nil, false
}

SizeBytes :: proc(columns: int, rows: int) -> [4]byte {
    return {u8(columns), u8(columns >> 8), u8(rows), u8(rows >> 8)}
}

SizeFrom :: proc(data: []byte) -> (columns: int, rows: int) {
    return int(data[0]) | int(data[1]) << 8, int(data[2]) | int(data[3]) << 8
}

@(test)
ProtocolTest :: proc(t: ^testing.T) {
    w: Wire
    defer delete(w.inbound)
    defer delete(w.outbound)
    key: tui.Key = {code = .CHARACTER, character = 'é', modifiers = {.CTRL}}
    testing.expect(t, EventSend(&w, key))
    testing.expect(t, EventSend(&w, tui.Resize{300, 70}))
    append(&w.inbound, ..w.outbound[:3])                 // a frame in two reads
    _, _, whole := WireNext(&w)
    testing.expect(t, !whole)
    append(&w.inbound, ..w.outbound[3:])
    kind, payload, ok := WireNext(&w)
    testing.expect(t, ok)
    event, decoded := EventDecode(kind, payload)
    testing.expect(t, decoded)
    testing.expect_value(t, event.(tui.Key), key)
    kind, payload, ok = WireNext(&w)
    event, decoded = EventDecode(kind, payload)
    testing.expect_value(t, event.(tui.Resize), tui.Resize{300, 70})
    info, line, read := PayloadRead(CommandPayload("ls -F x", {"/work", {"A=1", "B="}, "typed\x00in"})[1:])
    testing.expect(t, read)
    testing.expect_value(t, info.input, "typed\x00in")
    testing.expect_value(t, info.folder, "/work")
    testing.expect_value(t, line, "ls -F x")
    testing.expect_value(t, len(info.environ), 2)
    testing.expect_value(t, info.environ[1], "B=")
    _, _, read = PayloadRead({1, 0})
    testing.expect(t, !read)
    // words that survive the command line
    words: [8]string
    bytes: [256]byte
    commands: [4]CommandRange
    for text in ([]string{"plain", "two words", `a "b" \c`, "#{x}", "$y", ""}) {
        count, _, _, fine := CommandSplit(QuoteWord(text), words[:], bytes[:], commands[:])
        testing.expect(t, fine && count == 1 && commands[0].count == 1)
        testing.expect_value(t, words[0], text)
    }
}
