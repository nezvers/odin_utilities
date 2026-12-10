package mux

import "core:strings"
import "core:testing"
import tui "../tui"

// What a client and the server say to each other: frames of one byte of kind, four bytes of length (little endian) and the payload. The client sends keys, pastes,
// focus and size changes (not terminal bytes: the client's own `tui` reads its terminal), the server sends what to write on the terminal.

PROTOCOL_VERSION :: 1                                    // the first byte of ATTACH and COMMAND: a server left running by an older build says so
PROTOCOL_MISMATCH :: "the server was started by another version of mux: end it (kill the mux process) and start again"
PROTOCOL_PAYLOAD_MAX :: 1 << 20
PROTOCOL_BACKLOG_MAX :: 4 << 20                          // a client that does not read this much is not drawn for until it does

MessageKind :: enum u8 {
    ATTACH,                                              // version u8, columns u16, rows u16, a command line (new-session, attach-session)
    COMMAND,                                             // version u8, a command line, answered with REPLY
    KEY,                                                 // code u8, modifiers u8, character u32
    PASTE,                                               // the text
    FOCUS,                                               // gained u8
    RESIZE,                                              // columns u16, rows u16
    OUTPUT,                                              // bytes for the terminal
    EXIT,                                                // the client ends: a message to print
    REPLY,                                               // ok u8, the answer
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

// A command line as the payload of ATTACH (after the size) or COMMAND, in temp memory.
CommandPayload :: proc(text: string, size: []byte = nil) -> []byte {
    payload: [dynamic]byte = make([dynamic]byte, 0, 1 + len(size) + len(text), context.temp_allocator)
    append(&payload, PROTOCOL_VERSION)
    append(&payload, ..size)
    append(&payload, text)
    return payload[:]
}

// An event of the client's terminal as a frame; false for the ones that are not sent (the mouse).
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
        return false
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

// A word as it has to stand in a command line to be read as it is (`;` stays the separator of commands).
QuoteWord :: proc(word: string) -> string {
    if word == ";" {
        return ";"
    }
    if word != "" && !strings.contains_any(word, " \t\n\"'\\;#{}$~") {
        return word
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_byte(&out, '"')
    for r in word {
        if r == '"' || r == '\\' || r == '$' {
            strings.write_byte(&out, '\\')
        }
        strings.write_rune(&out, r)
    }
    strings.write_byte(&out, '"')
    return strings.to_string(out)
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
