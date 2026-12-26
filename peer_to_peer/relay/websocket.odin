#+build !js
package relay

// The server side of RFC 6455 for the browsers' transport of the relay: the opening handshake and the frames, on the connections of `TcpServer` (a connection that starts with
// `GET ` is a WebSocket, anything else the raw frames of tcp_server.odin). One binary message is one relay message (the WebSocket frames it, no length prefix of ours).
//
// Limits: a message is one frame (FIN set; fragmented messages are refused), at most FRAME_MAX bytes; client frames must be masked, as the RFC says; text messages, extensions and
// sub protocols are not taken; ping is answered, pong ignored, close ends the connection. No TLS here (a TLS terminating proxy in front serves `wss://`); no Origin check (the
// secrets of the rooms are the access control, a page of another site could use a secret it was given).

import "core:crypto/legacy/sha1"
import "core:encoding/base64"
import "core:strings"

WS_GUID :: "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
WS_ACCEPT_LENGTH :: 28                        // base64 of a 20 byte digest

WsOpcode :: enum u8 {
    CONTINUATION = 0x0,
    TEXT         = 0x1,
    BINARY       = 0x2,
    CLOSE        = 0x8,
    PING         = 0x9,
    PONG         = 0xA,
}

WsState :: enum u8 {
    NEED_MORE,                                // not a whole frame yet
    FRAME,
    BAD,                                      // unmasked, fragmented, reserved bits, too long: the connection ends
}

// `Sec-WebSocket-Accept` for a key: base64(sha1(key + GUID)). `out` takes WS_ACCEPT_LENGTH bytes.
WsAccept :: proc(key: string, out: []u8) -> bool {
    if len(out) < WS_ACCEPT_LENGTH || len(key) == 0 || len(key) > 64 { return false }
    context_: sha1.Context
    sha1.init(&context_)
    sha1.update(&context_, transmute([]u8)key)
    sha1.update(&context_, transmute([]u8)string(WS_GUID))
    digest: [sha1.DIGEST_SIZE]u8
    sha1.final(&context_, digest[:])
    encoded, error := base64.encode_into_buf(out[:WS_ACCEPT_LENGTH], digest[:])
    return error == nil && len(encoded) == WS_ACCEPT_LENGTH
}

// The answer to an opening request (the request without its final blank line is `head`), written to `out`; 0 when it is not a WebSocket request we take.
WsHandshake :: proc(head: string, out: []u8) -> int {
    if !strings.has_prefix(head, "GET ") { return 0 }
    key: string
    upgrade: bool
    rest: string = head
    for line in strings.split_lines_iterator(&rest) {
        colon: int = strings.index_byte(line, ':')
        if colon < 0 { continue }
        name, value: string = line[:colon], strings.trim_space(line[colon + 1:])
        if strings.equal_fold(name, "Sec-WebSocket-Key") { key = value }
        if strings.equal_fold(name, "Upgrade") && strings.equal_fold(value, "websocket") { upgrade = true }
    }
    accept: [WS_ACCEPT_LENGTH]u8
    if !upgrade || !WsAccept(key, accept[:]) { return 0 }
    prefix :: "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: "
    if len(out) < len(prefix) + WS_ACCEPT_LENGTH + 4 { return 0 }
    n: int = copy(out, prefix)
    n += copy(out[n:], accept[:])
    n += copy(out[n:], "\r\n\r\n")
    return n
}

// The header of a server frame (FIN set, not masked); returns its size (2 or 4 bytes)
WsFrameHeader :: proc(out: []u8, opcode: WsOpcode, length: int) -> int {
    assert(length <= 0xFFFF)
    out[0] = 0x80 | u8(opcode)
    if length < 126 {
        out[1] = u8(length)
        return 2
    }
    out[1], out[2], out[3] = 126, u8(length >> 8), u8(length)
    return 4
}

// The first frame of `input`, its payload unmasked in place. `consumed` is what to drop afterwards.
WsRead :: proc(input: []u8) -> (opcode: WsOpcode, payload: []u8, consumed: int, state: WsState) {
    if len(input) < 2 { return .CONTINUATION, nil, 0, .NEED_MORE }
    first, second: u8 = input[0], input[1]
    if first & 0x70 != 0 || first & 0x80 == 0 || second & 0x80 == 0 { return .CONTINUATION, nil, 0, .BAD }
    opcode = WsOpcode(first & 0x0F)
    switch opcode {
    case .BINARY, .CLOSE, .PING, .PONG:
    case .TEXT, .CONTINUATION: return opcode, nil, 0, .BAD
    case: return opcode, nil, 0, .BAD
    }
    length: int = int(second & 0x7F)
    header: int = 2
    if length == 127 { return opcode, nil, 0, .BAD }
    if length == 126 {
        if len(input) < 4 { return opcode, nil, 0, .NEED_MORE }
        length = int(input[2]) << 8 | int(input[3])
        header = 4
    }
    if length > FRAME_MAX || (opcode != .BINARY && length > 125) { return opcode, nil, 0, .BAD }
    if len(input) < header + 4 + length { return opcode, nil, 0, .NEED_MORE }
    mask: [4]u8 = {input[header], input[header + 1], input[header + 2], input[header + 3]}
    payload = input[header + 4:header + 4 + length]
    for i in 0 ..< length { payload[i] ~= mask[i & 3] }
    return opcode, payload, header + 4 + length, .FRAME
}

// A client frame for tests and tools: masked, FIN set
WsClientFrame :: proc(out: []u8, opcode: WsOpcode, data: []u8, mask: [4]u8) -> int {
    assert(len(data) <= 0xFFFF)
    mask: [4]u8 = mask
    out[0] = 0x80 | u8(opcode)
    n: int = 2
    if len(data) < 126 {
        out[1] = 0x80 | u8(len(data))
    } else {
        out[1], out[2], out[3] = 0x80 | 126, u8(len(data) >> 8), u8(len(data))
        n = 4
    }
    copy(out[n:], mask[:])
    n += 4
    for b, i in data { out[n + i] = b ~ mask[i & 3] }
    return n + len(data)
}
