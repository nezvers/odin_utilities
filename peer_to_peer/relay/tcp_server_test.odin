#+build !js
package relay

import "core:net"
import "core:testing"
import "core:time"

// A client of the tests: a non blocking socket and what it has read
Client :: struct {
    socket: net.TCP_Socket,
    buffer: [4096]u8,
    length: int,
    closed: bool,
}

client_open :: proc(port: int) -> (client: Client, ok: bool) {
    socket, error := net.dial_tcp_from_endpoint({address = net.IP4_Loopback, port = port})
    if error != nil { return {}, false }
    net.set_blocking(socket, false)
    return {socket = socket}, true
}

client_send :: proc(client: ^Client, data: []u8) {
    frame: [2 + FRAME_MAX]u8
    n: int = FrameWrite(frame[:], data)
    net.send_tcp(client.socket, frame[:n])
}

client_auth :: proc(client: ^Client, name: string, secret: Secret) {
    message: [2 + NAME_MAX + SECRET_LENGTH]u8
    message[0], message[1] = AUTH, u8(len(name))
    copy(message[2:], name)
    secret: Secret = secret
    copy(message[2 + len(name):], secret[:])
    client_send(client, message[:2 + len(name) + SECRET_LENGTH])
}

// The next frame, if a whole one has arrived
client_take :: proc(client: ^Client, out: []u8) -> (size: int, ok: bool) {
    for {
        if client.length >= 2 {
            length: int = int(client.buffer[0]) | int(client.buffer[1]) << 8
            if client.length >= 2 + length {
                size = copy(out, client.buffer[2:2 + length])
                copy(client.buffer[:], client.buffer[2 + length:client.length])
                client.length -= 2 + length
                return size, true
            }
        }
        count, error := net.recv_tcp(client.socket, client.buffer[client.length:])
        if error != nil || count == 0 {
            if error != nil && error != net.TCP_Recv_Error.Would_Block && error != net.TCP_Recv_Error.Timeout { client.closed = true }
            if error == nil && count == 0 { client.closed = true }
            return 0, false
        }
        client.length += count
    }
}

// Updates the server until `client` has a frame (or about two seconds went by)
wait_frame :: proc(server: ^TcpServer, client: ^Client, out: []u8, now: ^i64) -> (size: int, ok: bool) {
    for _ in 0 ..< 2000 {
        TcpServerUpdate(server, now^)
        if size, ok = client_take(client, out); ok { return }
        if client.closed { return }
        now^ += 1
        time.sleep(time.Millisecond)
    }
    return 0, false
}

@(test)
test_clients_talk_through_the_relay_over_tcp :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    now: i64

    host_secret, _ := RelayCreateRoom(&server.relay, "room", now)
    guest_secret, _ := RelayJoin(&server.relay, "room")
    host, host_ok := client_open(port)
    guest, guest_ok := client_open(port)
    if !testing.expect(t, host_ok && guest_ok) { return }
    defer net.close(host.socket)
    defer net.close(guest.socket)

    out: [64]u8
    client_auth(&host, "room", host_secret)
    size, got := wait_frame(server, &host, out[:], &now)
    testing.expect(t, got && size == 1 && out[0] == u8(Server.AUTHENTICATED))

    client_auth(&guest, "room", guest_secret)
    size, got = wait_frame(server, &guest, out[:], &now)
    testing.expect(t, got && size == 1 && out[0] == u8(Server.AUTHENTICATED))
    size, got = wait_frame(server, &host, out[:], &now)
    testing.expect(t, got && size == 5 && out[0] == u8(Server.CLIENT_CONNECTED))
    guest_id: u32 = get_u32(out[1:])

    client_send(&guest, {1, 2, 3, 4})
    size, got = wait_frame(server, &host, out[:], &now)
    testing.expect(t, got && size == 9 && out[0] == u8(Server.CLIENT_DATA) && out[5] == 1 && out[8] == 4)

    reply: [8]u8 = {u8(Host.SEND_ONE), 0, 0, 0, 0, 9, 8, 7}
    put_u32(reply[1:], guest_id)
    client_send(&host, reply[:])
    size, got = wait_frame(server, &guest, out[:], &now)
    testing.expect(t, got && size == 3 && out[0] == 9 && out[2] == 7)

    // the guest goes: the host is told
    net.close(guest.socket)
    size, got = wait_frame(server, &host, out[:], &now)
    testing.expect(t, got && out[0] == u8(Server.CLIENT_DISCONNECTED))
    testing.expect_value(t, RelayStats(&server.relay).players, 1)
}

@(test)
test_a_wrong_secret_and_a_hostile_frame_end_the_connection :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    now: i64
    RelayCreateRoom(&server.relay, "room", now)

    wrong, _ := client_open(port)
    defer net.close(wrong.socket)
    client_auth(&wrong, "room", Secret{})
    out: [64]u8
    size, got := wait_frame(server, &wrong, out[:], &now)
    testing.expect(t, got && size == 1 && out[0] == u8(Server.AUTHENTICATION_FAILED))
    wait_frame(server, &wrong, out[:], &now)
    testing.expect(t, wrong.closed)

    // a length of 0 and a length above the limit
    bad, _ := client_open(port)
    defer net.close(bad.socket)
    net.send_tcp(bad.socket, {0, 0})
    wait_frame(server, &bad, out[:], &now)
    testing.expect(t, bad.closed)
    big, _ := client_open(port)
    defer net.close(big.socket)
    net.send_tcp(big.socket, {0xFF, 0xFF, 1})
    wait_frame(server, &big, out[:], &now)
    testing.expect(t, big.closed)
    testing.expect_value(t, RelayStats(&server.relay).connections, 0)
}

@(test)
test_a_silent_connection_is_closed_after_the_timeout :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    now: i64
    quiet, _ := client_open(port)
    defer net.close(quiet.socket)
    for _ in 0 ..< 200 {
        TcpServerUpdate(server, now)
        if RelayStats(&server.relay).connections > 0 { break }
        time.sleep(time.Millisecond)
    }
    testing.expect_value(t, RelayStats(&server.relay).connections, 1)
    TcpServerUpdate(server, now + AUTH_TIMEOUT_MS)
    testing.expect_value(t, RelayStats(&server.relay).connections, 0)
}

@(test)
test_an_address_with_many_failed_logins_is_refused_for_a_while :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    now: i64
    out: [64]u8
    for _ in 0 ..< FAILURES_MAX {
        client, _ := client_open(port)
        client_auth(&client, "none", Secret{})
        wait_frame(server, &client, out[:], &now)
        net.close(client.socket)
    }
    testing.expect_value(t, RelayStats(&server.relay).failures, u64(FAILURES_MAX))
    refused, _ := client_open(port)
    defer net.close(refused.socket)
    wait_frame(server, &refused, out[:], &now)
    testing.expect(t, refused.closed)
    testing.expect_value(t, RelayStats(&server.relay).refused, u64(1))

    // after the ban the address may connect again
    now += BAN_MS
    host_secret, _ := RelayCreateRoom(&server.relay, "room", now)
    later, _ := client_open(port)
    defer net.close(later.socket)
    client_auth(&later, "room", host_secret)
    size, got := wait_frame(server, &later, out[:], &now)
    testing.expect(t, got && size == 1 && out[0] == u8(Server.AUTHENTICATED))
}

@(test)
test_a_connection_that_sends_too_much_is_closed :: proc(t: ^testing.T) {
    server: ^TcpServer = new(TcpServer)
    defer free(server)
    port, ok := TcpServerInit(server, net.IP4_Loopback, 0)
    if !testing.expect(t, ok) { return }
    defer TcpServerClose(server)
    now: i64
    out: [64]u8
    host_secret, _ := RelayCreateRoom(&server.relay, "room", now)
    host, _ := client_open(port)
    defer net.close(host.socket)
    client_auth(&host, "room", host_secret)
    wait_frame(server, &host, out[:], &now)

    // keep alive frames padded to the largest size; the clock stands still, so the bucket only empties
    padded: [FRAME_MAX]u8
    padded[0] = u8(Host.KEEPALIVE)
    sent: int
    for _ in 0 ..< 20000 {
        frame: [2 + FRAME_MAX]u8
        n: int = FrameWrite(frame[:], padded[:])
        count, error := net.send_tcp(host.socket, frame[:n])
        if error == net.TCP_Send_Error.Would_Block {
            // the send buffer is full while the server has not read yet (a busy computer): let it read, then go on
            TcpServerUpdate(server, now)
            time.sleep(time.Millisecond)
            continue
        }
        if error != nil { break }
        sent += count
        TcpServerUpdate(server, now)
        if RelayStats(&server.relay).rate_limited > 0 { break }
    }
    for _ in 0 ..< 200 {
        TcpServerUpdate(server, now)
        if RelayStats(&server.relay).rate_limited > 0 { break }
        time.sleep(time.Millisecond)
    }
    testing.expect_value(t, RelayStats(&server.relay).rate_limited, u64(1))
    testing.expect(t, sent >= BURST)
    testing.expect_value(t, RelayStats(&server.relay).connections, 0)
}
