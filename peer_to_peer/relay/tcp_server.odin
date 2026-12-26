#+build !js
package relay

// The transport of the relay for stream clients: one TCP connection per client, a frame is [length u16 LE][payload] (payload 1 to FRAME_MAX bytes, the messages of relay.odin).
// This is the lean peer record the relay needs (peer_to_peer/RELAY.md, 1): a `Link` keeps half a megabyte per peer, a slot here is about 18 kB and the order and the repair of
// lost packets are TCP's job. A connection that does not send its authentication within AUTH_TIMEOUT_MS is closed, so does one whose output queue is full (the relay cannot
// keep a reliable queue for it). One thread calls `TcpServerUpdate`; the sockets are non blocking and nothing waits.
//
// Limits: no TLS (put a TLS terminating proxy in front), no WebSocket framing (the browsers' transport is a separate step), one thread, polling instead of a readiness wait.

import "core:net"
import "core:strings"

FRAME_MAX :: 1500
IN_SIZE :: 4096                               // a whole frame, or the headers of a WebSocket opening request
OUT_SIZE :: 16 * 1024
AUTH_TIMEOUT_MS :: 10_000
RATE :: #config(RELAY_RATE, 262_144)          // bytes a second one connection may send, sustained
BURST :: RATE * 2
FAILURES_MAX :: 5                             // failed authentications of one address within FAILURE_WINDOW_MS ...
FAILURE_WINDOW_MS :: 60_000
BAN_MS :: 60_000                              // ... and its connections are refused for this long
BANS :: 256

Ban :: struct {
    address:      u32,                        // 0: free
    failures:     int,
    window_start: i64,
    until:        i64,
}

Mode :: enum u8 {
    UNKNOWN,                                  // nothing read yet
    RAW,                                      // [length u16 LE][payload]
    WEBSOCKET,                                // one message per binary frame, after the handshake (websocket.odin)
}

Slot :: struct {
    used:      bool,
    closing:   bool,                          // flush what is queued, then close
    mode:      Mode,
    handshaken: bool,
    socket:    net.TCP_Socket,
    id:        u32,
    since:     i64,
    address:   u32,                           // IPv4 of the client, 0 when it has none
    tokens:    i64,                           // bytes it may still send now
    refilled:  i64,
    in_length: int,
    out_length: int,
    input:     [IN_SIZE]u8,
    output:    [OUT_SIZE]u8,
}

TcpServer :: struct {
    relay:    Relay,
    listener: net.TCP_Socket,
    open:     bool,
    bans:     [BANS]Ban,
    slots:    [MAX_CONNECTIONS]Slot,
    now:      i64,
}

// `port` 0: the system picks one; the port in use is returned. Heap allocate the server (about 18 MB with the default capacities).
TcpServerInit :: proc(server: ^TcpServer, address: net.Address, port: int) -> (bound: int, ok: bool) {
    server.relay = {}
    RelayInit(&server.relay, server, tcp_send, tcp_kick)
    listener, error := net.listen_tcp({address = address, port = port})
    if error != nil { return 0, false }
    endpoint, endpoint_error := net.bound_endpoint(listener)
    if endpoint_error != nil { net.close(listener); return 0, false }
    net.set_blocking(listener, false)
    server.listener, server.open = listener, true
    return endpoint.port, true
}

TcpServerClose :: proc(server: ^TcpServer) {
    for &slot in server.slots {
        if slot.used { net.close(slot.socket); slot = {} }
    }
    if server.open { net.close(server.listener); server.open = false }
}

// Accepts, reads, hands the frames to the relay, writes what it queued. Call every few milliseconds.
TcpServerUpdate :: proc(server: ^TcpServer, now_ms: i64) {
    server.now = now_ms
    for {
        client, source, error := net.accept_tcp(server.listener)
        if error != nil { break }
        net.set_blocking(client, false)
        address: u32 = address_of(source.address)
        id: u32 = 0
        if !banned(server, address, now_ms) { id = RelayConnected(&server.relay) }
        if id == 0 { server.relay.refused += 1; net.close(client); continue }
        slot: ^Slot = &server.slots[id & 0xFFFF]
        slot^ = {used = true, socket = client, id = id, since = now_ms, address = address, tokens = BURST, refilled = now_ms}
    }
    for &slot in server.slots {
        if !slot.used { continue }
        if !slot.closing { slot_read(server, &slot) }
        if !slot.closing {
            connection: ^Connection = connection_get(&server.relay, slot.id)
            if connection != nil && connection.room < 0 && now_ms - slot.since >= AUTH_TIMEOUT_MS { slot.closing = true }
        }
        slot_flush(&slot)
        if slot.closing {
            id: u32 = slot.id
            net.close(slot.socket)
            slot = {}
            RelayDisconnected(&server.relay, id, now_ms)
        }
    }
}

@(private)
slot_read :: proc(server: ^TcpServer, slot: ^Slot) {
    for slot.in_length < IN_SIZE {
        // a token bucket: RATE bytes a second, BURST at most; a connection that spends more than it has is closed
        slot.tokens = min(BURST, slot.tokens + (server.now - slot.refilled) * RATE / 1000)
        slot.refilled = server.now
        count, error := net.recv_tcp(slot.socket, slot.input[slot.in_length:])
        if error != nil || count == 0 {
            // nothing to read now is not an end; anything else is
            if error != nil && (error == net.TCP_Recv_Error.Would_Block || error == net.TCP_Recv_Error.Timeout) { break }
            slot.closing = true
            return
        }
        slot.in_length += count
        slot.tokens -= i64(count)
        if slot.tokens < 0 {
            server.relay.rate_limited += 1
            slot.closing = true
            return
        }
        slot_process(server, slot)
        if slot.closing { return }
    }
}

// Takes the whole messages out of the input
@(private)
slot_process :: proc(server: ^TcpServer, slot: ^Slot) {
    for slot.in_length >= 2 && !slot.closing {
        input: []u8 = slot.input[:slot.in_length]
        if slot.mode == .UNKNOWN {
            // "GE" read as a length is above FRAME_MAX, so the two ways to start cannot be mixed up
            if input[0] == 'G' && input[1] == 'E' {
                if slot.in_length < 4 { return }
                slot.mode = .WEBSOCKET if string(input[:4]) == "GET " else .RAW
            } else {
                slot.mode = .RAW
            }
        }
        consumed: int
        message: []u8
        switch slot.mode {
        case .RAW, .UNKNOWN:
            length: int = int(input[0]) | int(input[1]) << 8
            if length == 0 || length > FRAME_MAX { slot.closing = true; return }
            if slot.in_length < 2 + length { return }
            message, consumed = input[2:2 + length], 2 + length
        case .WEBSOCKET:
            if slot.handshaken {
                opcode, payload, used, state := WsRead(input)
                if state == .NEED_MORE { return }
                if state == .BAD { slot.closing = true; return }
                consumed = used
                #partial switch opcode {
                case .BINARY: message = payload
                case .PING: slot_queue(slot, .PONG, payload)
                case .CLOSE: slot.closing = true
                }
            } else {
                end: int = strings.index(string(input), "\r\n\r\n")
                if end < 0 {
                    if slot.in_length >= IN_SIZE { slot.closing = true }
                    return
                }
                answer: [256]u8
                n: int = WsHandshake(string(input[:end]), answer[:])
                if n == 0 || slot.out_length + n > OUT_SIZE { slot.closing = true; return }
                copy(slot.output[slot.out_length:], answer[:n])
                slot.out_length += n
                slot.handshaken = true
                consumed = end + 4
            }
        }
        if len(message) > 0 {
            failures: u64 = server.relay.failures
            RelayReceive(&server.relay, slot.id, message, server.now)
            if server.relay.failures != failures { note_failure(server, slot.address, server.now) }
        }
        copy(slot.input[:], slot.input[consumed:slot.in_length])
        slot.in_length -= consumed
    }
}

@(private)
slot_flush :: proc(slot: ^Slot) {
    for slot.out_length > 0 {
        count, error := net.send_tcp(slot.socket, slot.output[:slot.out_length])
        if error != nil || count <= 0 {
            if error != net.TCP_Send_Error.None && error != nil && error != net.TCP_Send_Error.Would_Block {
                // a hard error: nothing more can be said to this client
                slot.out_length, slot.closing = 0, true
            }
            return
        }
        copy(slot.output[:], slot.output[count:slot.out_length])
        slot.out_length -= count
    }
}

@(private)
tcp_send :: proc(user: rawptr, connection: u32, data: []byte) {
    server: ^TcpServer = cast(^TcpServer)user
    slot: ^Slot = &server.slots[connection & 0xFFFF]
    if !slot.used || slot.id != connection || slot.closing { return }
    slot_queue(slot, .BINARY, data)
}

// Queues one message in the framing of the connection; a queue that is full ends the connection
@(private)
slot_queue :: proc(slot: ^Slot, opcode: WsOpcode, data: []byte) {
    header: [4]u8
    n: int
    if slot.mode == .WEBSOCKET {
        n = WsFrameHeader(header[:], opcode, len(data))
    } else {
        header[0], header[1] = u8(len(data)), u8(len(data) >> 8)
        n = 2
    }
    if len(data) == 0 || len(data) > FRAME_MAX || slot.out_length + n + len(data) > OUT_SIZE {
        slot.closing = true                   // it cannot keep up: a reliable queue that is full ends the connection
        return
    }
    copy(slot.output[slot.out_length:], header[:n])
    copy(slot.output[slot.out_length + n:], data)
    slot.out_length += n + len(data)
}

@(private)
tcp_kick :: proc(user: rawptr, connection: u32) {
    server: ^TcpServer = cast(^TcpServer)user
    slot: ^Slot = &server.slots[connection & 0xFFFF]
    if slot.used && slot.id == connection { slot.closing = true }
}

// One frame for a client to write: [length u16 LE][data]; returns the bytes used
FrameWrite :: proc(out: []u8, data: []u8) -> int {
    assert(len(data) > 0 && len(data) <= FRAME_MAX && len(out) >= 2 + len(data))
    out[0], out[1] = u8(len(data)), u8(len(data) >> 8)
    copy(out[2:], data)
    return 2 + len(data)
}

// ---- failed authentications: an address that fails FAILURES_MAX times in a minute is refused for a minute

address_of :: proc(address: net.Address) -> u32 {
    ip4, ok := address.(net.IP4_Address)
    if !ok { return 0 }
    return u32(ip4[0]) << 24 | u32(ip4[1]) << 16 | u32(ip4[2]) << 8 | u32(ip4[3])
}

@(private)
banned :: proc(server: ^TcpServer, address: u32, now_ms: i64) -> bool {
    if address == 0 { return false }
    for &ban in server.bans {
        if ban.address == address { return now_ms < ban.until }
    }
    return false
}

@(private)
note_failure :: proc(server: ^TcpServer, address: u32, now_ms: i64) {
    if address == 0 { return }
    entry: ^Ban
    for &ban in server.bans {
        if ban.address == address { entry = &ban; break }
    }
    if entry == nil {
        // a free entry, else the one that is of least use: not banned, oldest window
        for &ban in server.bans {
            if ban.address == 0 { entry = &ban; break }
            if now_ms >= ban.until && (entry == nil || ban.window_start < entry.window_start) { entry = &ban }
        }
        if entry == nil { return }             // all banned: nothing to add
        entry^ = {address = address, window_start = now_ms}
    }
    if now_ms - entry.window_start >= FAILURE_WINDOW_MS { entry.failures, entry.window_start = 0, now_ms }
    entry.failures += 1
    if entry.failures >= FAILURES_MAX { entry.until, entry.failures = now_ms + BAN_MS, 0 }
}
