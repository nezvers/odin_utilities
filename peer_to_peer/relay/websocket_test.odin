#+build !js
package relay

import "core:net"
import "core:strings"
import "core:testing"

@(test)
test_the_handshake_answer_of_the_rfc :: proc(t: ^testing.T) {
    accept: [WS_ACCEPT_LENGTH]u8
    testing.expect(t, WsAccept("dGhlIHNhbXBsZSBub25jZQ==", accept[:]))
    testing.expect_value(t, string(accept[:]), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    out: [256]u8
    request := "GET /relay HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13"
    n: int = WsHandshake(request, out[:])
    testing.expect(t, n > 0 && strings.contains(string(out[:n]), "101 Switching Protocols") && strings.contains(string(out[:n]), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
    testing.expect_value(t, WsHandshake("GET / HTTP/1.1\r\nHost: x", out[:]), 0)             // no upgrade, no key
    testing.expect_value(t, WsHandshake("POST / HTTP/1.1", out[:]), 0)
}

@(test)
test_frames_are_read_unmasked_and_bad_ones_refused :: proc(t: ^testing.T) {
    frame: [2 + 4 + 300]u8
    data: [200]u8
    for i in 0 ..< len(data) { data[i] = u8(i) }
    n: int = WsClientFrame(frame[:], .BINARY, data[:], {1, 2, 3, 4})
    opcode, payload, consumed, state := WsRead(frame[:n - 1])
    testing.expect_value(t, state, WsState.NEED_MORE)
    opcode, payload, consumed, state = WsRead(frame[:n])
    testing.expect(t, state == .FRAME && opcode == .BINARY && consumed == n && len(payload) == 200 && payload[199] == 199)

    // not masked, fragmented (no FIN), reserved bit, text, 64 bit length, too long
    _, _, _, state = WsRead({0x82, 0x01, 0x05})
    testing.expect_value(t, state, WsState.BAD)
    _, _, _, state = WsRead({0x02, 0x81, 0, 0, 0, 0, 1})
    testing.expect_value(t, state, WsState.BAD)
    _, _, _, state = WsRead({0xC2, 0x81, 0, 0, 0, 0, 1})
    testing.expect_value(t, state, WsState.BAD)
    _, _, _, state = WsRead({0x81, 0x81, 0, 0, 0, 0, 1})
    testing.expect_value(t, state, WsState.BAD)
    _, _, _, state = WsRead({0x82, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0})
    testing.expect_value(t, state, WsState.BAD)
    _, _, _, state = WsRead({0x82, 0xFE, 0xFF, 0xFF, 0, 0, 0, 0})
    testing.expect_value(t, state, WsState.BAD)
}

// A browser style client: handshake, then masked binary frames, answers unmasked
ws_open :: proc(server: ^TcpServer, port: int, now: ^i64) -> (client: Client, ok: bool) {
    client = client_open(port) or_return
    request := "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
    net.send_tcp(client.socket, transmute([]u8)request)
    for _ in 0 ..< 2000 {
        TcpServerUpdate(server, now^)
        count, error := net.recv_tcp(client.socket, client.buffer[client.length:])
        if error == nil && count > 0 { client.length += count }
        if strings.contains(string(client.buffer[:client.length]), "\r\n\r\n") { break }
        now^ += 1
    }
    text: string = string(client.buffer[:client.length])
    ok = strings.has_prefix(text, "HTTP/1.1 101") && strings.contains(text, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    client.length = 0
    return
}

ws_send :: proc(client: ^Client, data: []u8) {
    frame: [8 + FRAME_MAX]u8
    n: int = WsClientFrame(frame[:], .BINARY, data, {9, 8, 7, 6})
    net.send_tcp(client.socket, frame[:n])
}

// The next unmasked server frame
ws_take :: proc(server: ^TcpServer, client: ^Client, out: []u8, now: ^i64) -> (size: int, opcode: WsOpcode, ok: bool) {
    for _ in 0 ..< 2000 {
        TcpServerUpdate(server, now^)
        count, error := net.recv_tcp(client.socket, client.buffer[client.length:])
        if error == nil && count > 0 { client.length += count }
        if client.length >= 2 {
            length: int = int(client.buffer[1] & 0x7F)
            header: int = 2
            if length == 126 && client.length >= 4 { length, header = int(client.buffer[2]) << 8 | int(client.buffer[3]), 4 }
            if length != 126 && client.length >= header + length {
                size = copy(out, client.buffer[header:header + length])
                opcode = WsOpcode(client.buffer[0] & 0x0F)
                copy(client.buffer[:], client.buffer[header + length:client.length])
                client.length -= header + length
                return size, opcode, true
            }
        }
        now^ += 1
    }
    return 0, .CLOSE, false
}

@(test)
test_a_browser_and_a_tcp_client_share_a_room :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    now: i64
    host_secret, _ := RelayCreateRoom(&server.relay, "room", now)
    guest_secret, _ := RelayJoin(&server.relay, "room")

    page, page_ok := ws_open(server, port, &now)
    if !testing.expect(t, page_ok) { return }
    defer net.close(page.socket)
    auth_message: [2 + 4 + SECRET_LENGTH]u8
    auth_message[0], auth_message[1] = AUTH, 4
    copy(auth_message[2:], "room")
    copy(auth_message[6:], host_secret[:])
    ws_send(&page, auth_message[:])
    out: [64]u8
    size, opcode, got := ws_take(server, &page, out[:], &now)
    testing.expect(t, got && opcode == .BINARY && size == 1 && out[0] == u8(Server.AUTHENTICATED))

    guest, _ := client_open(port)
    defer net.close(guest.socket)
    client_auth(&guest, "room", guest_secret)
    size, got = wait_frame(server, &guest, out[:], &now)
    testing.expect(t, got && out[0] == u8(Server.AUTHENTICATED))
    size, opcode, got = ws_take(server, &page, out[:], &now)
    testing.expect(t, got && size == 5 && out[0] == u8(Server.CLIENT_CONNECTED))
    guest_id: u32 = get_u32(out[1:])

    client_send(&guest, {5, 6})
    size, opcode, got = ws_take(server, &page, out[:], &now)
    testing.expect(t, got && size == 7 && out[0] == u8(Server.CLIENT_DATA) && out[5] == 5)

    reply: [6]u8 = {u8(Host.SEND_ONE), 0, 0, 0, 0, 42}
    put_u32(reply[1:], guest_id)
    ws_send(&page, reply[:])
    size, got = wait_frame(server, &guest, out[:], &now)
    testing.expect(t, got && size == 1 && out[0] == 42)

    // a ping is answered with a pong that carries the same bytes
    frame: [16]u8
    n: int = WsClientFrame(frame[:], .PING, {1, 2, 3}, {4, 4, 4, 4})
    net.send_tcp(page.socket, frame[:n])
    size, opcode, got = ws_take(server, &page, out[:], &now)
    testing.expect(t, got && opcode == .PONG && size == 3 && out[2] == 3)
}

@(test)
test_a_page_that_sends_an_unmasked_frame_is_dropped :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    now: i64
    page, page_ok := ws_open(server, port, &now)
    if !testing.expect(t, page_ok) { return }
    defer net.close(page.socket)
    net.send_tcp(page.socket, {0x82, 0x02, 1, 2})
    for _ in 0 ..< 100 { TcpServerUpdate(server, now) }
    testing.expect_value(t, RelayStats(&server.relay).connections, 0)
}

@(test)
test_a_page_behind_a_proxy_is_refused_by_its_forwarded_address :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    server.trust_proxy = true
    now: i64
    // the address 203.0.113.5 failed too often; the proxy's own address is not banned
    for _ in 0 ..< FAILURES_MAX { LimiterNote(&server.limiter, 203 << 24 | 113 << 8 | 5, now) }
    request := "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nX-Forwarded-For: 203.0.113.5\r\n\r\n"
    banned_client, _ := client_open(port)
    defer net.close(banned_client.socket)
    net.send_tcp(banned_client.socket, transmute([]u8)request)
    out: [64]u8
    wait_frame(server, &banned_client, out[:], &now)
    testing.expect(t, banned_client.closed)

    other, other_ok := ws_open(server, port, &now)
    testing.expect(t, other_ok)
    net.close(other.socket)
}
