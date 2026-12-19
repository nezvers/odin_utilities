#+build !js
package tunnel

// TCP connections over a p2p Link: a SpacetimeDB server speaks TCP (HTTP and a websocket), p2p connects two programs over UDP through NATs. The host side of a tunnel dials the server on its own
// machine for every connection a guest opens; the guest side listens on a local port, so a client that connects to `127.0.0.1:<port>` talks to the server of the host as if it were local
// (the whole of `spacetimedb` works through it: identities, publishing, the websocket). Several connections at once (a REST call is a connection of its own) and several guests.
//
//     host:  TunnelHostInit(&tunnel, link, {address = net.IP4_Loopback, port = 3000})
//     guest: TunnelGuestInit(&tunnel, link, 0, 3300)                 // clients connect to 127.0.0.1:3300
//     every frame, after p2p.LinkUpdate: TunnelUpdate(&tunnel, now)
//
// The tunnel owns the messages of its Link (it reads the inbox). Frames are `[kind u8][connection u16][bytes]` in reliable Link messages, so a stream arrives complete and in order; a socket
// is read only while the Link has room, which is the back pressure. Fixed storage: no allocation after the Tunnel exists (about 0.6 MB: place it once).

import "core:crypto"
import "core:net"
import p2p "../../peer_to_peer"
import "core:testing"
import "core:time"
import wait_for "../../timed_wait"

MAX_CONNECTIONS :: 32
CHUNK :: p2p.MAX_PAYLOAD - 3                    // bytes of a stream in one frame
GONE_MS :: 5000                                  // a peer without a path for this long: its connections are dropped (host)
OUT_BUFFER :: 1 << 14                           // bytes waiting for a socket that cannot take them yet

FrameKind :: enum u8 {
    OPEN = 1,
    DATA = 2,
    CLOSE = 3,
}

Mode :: enum u8 {
    NONE,
    HOST,
    GUEST,
}

Connection :: struct {
    active: bool,
    peer: int,
    id: u16,
    socket: net.TCP_Socket,
    out: [OUT_BUFFER]u8,        // from the Link to the socket
    out_length: int,
    frame: [p2p.MAX_PAYLOAD]u8, // a frame read from the socket that the Link had no room for yet
    frame_length: int,
    close_after_flush: bool,
    gone_since: i64,            // host: since when the peer of this connection has no path (0: it has one)
}

Tunnel :: struct {
    mode: Mode,
    link: ^p2p.Link,
    peer: int,                  // guest: the peer that is the host
    target: net.Endpoint,       // host: the server that connections go to
    listener: net.TCP_Socket,   // guest: where clients connect
    port: int,
    next_id: u16,
    connections: [MAX_CONNECTIONS]Connection,
    opened: int,                // statistics: connections made, bytes carried each way
    bytes_in: int,
    bytes_out: int,
}

// The host side: every OPEN of a guest dials `target`. The tunnel works with every peer of the Link.
TunnelHostInit :: proc(tunnel: ^Tunnel, link: ^p2p.Link, target: net.Endpoint) {
    tunnel^ = {mode = .HOST, link = link, target = target}
}

// The guest side: listens on 127.0.0.1:`port` (0: any free port, read it from `tunnel.port`) and sends what comes in to `peer` (the host: 0). False when the port cannot be bound.
TunnelGuestInit :: proc(tunnel: ^Tunnel, link: ^p2p.Link, peer: int, port: int) -> bool {
    tunnel^ = {mode = .GUEST, link = link, peer = peer}
    // ids start somewhere random: a host that still holds a connection of an earlier guest of this peer slot (it left without a CLOSE) must not take its data for ours, and data that
    // is still on its way for that old id finds no connection here and is dropped
    start: [2]u8
    crypto.rand_bytes(start[:])
    tunnel.next_id = u16(start[0]) | u16(start[1]) << 8
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = port})
    if listen_error != nil { return false }
    endpoint, endpoint_error := net.bound_endpoint(listener)
    if endpoint_error != nil {
        net.close(listener)
        return false
    }
    net.set_blocking(listener, false)
    tunnel.listener, tunnel.port = listener, endpoint.port
    return true
}

// A guest tells the host about each open connection (a CLOSE frame, sent at once) before it lets go: the host then ends them now and the server sees its clients leave, instead of
// waiting for the host to notice that the whole peer is gone (a ghost player stayed on the field until then). Call `p2p.LinkUpdate` before closing the link so that the frames are out.
TunnelClose :: proc(tunnel: ^Tunnel) {
    now: i64 = p2p.LinkNow()
    for &connection in tunnel.connections {
        if connection.active && tunnel.mode == .GUEST && tunnel.link != nil { sendFrame(tunnel, connection.peer, .CLOSE, connection.id, now) }
        if connection.active { net.close(connection.socket) }
        connection = {}
    }
    if tunnel.mode == .GUEST { net.close(tunnel.listener) }
    tunnel.mode = .NONE
}

TunnelConnectionCount :: proc(tunnel: ^Tunnel) -> (count: int) {
    for &connection in tunnel.connections { if connection.active { count += 1 } }
    return
}

@(private)
sendFrame :: proc(tunnel: ^Tunnel, peer: int, kind: FrameKind, id: u16, now: i64) -> bool {
    frame: [3]u8 = {u8(kind), u8(id), u8(id >> 8)}
    return p2p.LinkSend(tunnel.link, peer, frame[:], true, now)
}

@(private)
freeSlot :: proc(tunnel: ^Tunnel) -> ^Connection {
    for &connection in tunnel.connections {
        if !connection.active { return &connection }
    }
    return nil
}

@(private)
find :: proc(tunnel: ^Tunnel, peer: int, id: u16) -> ^Connection {
    for &connection in tunnel.connections {
        if connection.active && connection.peer == peer && connection.id == id { return &connection }
    }
    return nil
}

@(private)
drop :: proc(connection: ^Connection) {
    if connection.active { net.close(connection.socket) }
    connection^ = {}
}

// One step: new local connections (guest), the frames of the Link, and every socket: what the Link brought goes out, what the socket has goes into the Link. Call it once a frame after
// `p2p.LinkUpdate`. Returns how many frames came in (nothing to do when 0 and the sockets are quiet).
TunnelUpdate :: proc(tunnel: ^Tunnel, now: i64) -> (frames: int) {
    if tunnel.mode == .NONE { return }
    if tunnel.mode == .GUEST { acceptLocal(tunnel, now) }
    buffer: [p2p.MAX_PAYLOAD]u8
    for {
        peer, length, ok := p2p.LinkReceive(tunnel.link, buffer[:])
        if !ok { break }
        frames += 1
        if length < 3 { continue }
        id: u16 = u16(buffer[1]) | u16(buffer[2]) << 8
        switch FrameKind(buffer[0]) {
        case .OPEN:
            if tunnel.mode == .HOST { openRemote(tunnel, peer, id, now) }
        case .DATA:
            connection: ^Connection = find(tunnel, peer, id)
            if connection == nil { continue }
            data: []u8 = buffer[3:length]
            if connection.out_length + len(data) > OUT_BUFFER {
                drop(connection)                    // a socket that does not take what comes: the connection is over
                sendFrame(tunnel, peer, .CLOSE, id, now)
                continue
            }
            copy(connection.out[connection.out_length:], data)
            connection.out_length += len(data)
            tunnel.bytes_in += len(data)
        case .CLOSE:
            connection: ^Connection = find(tunnel, peer, id)
            if connection != nil { connection.close_after_flush = true }
        }
    }
    for &connection in tunnel.connections {
        if !connection.active { continue }
        // the host lets go of the connections of a guest that has been gone for a while (its program ended without a CLOSE): else they pile up until the 32 places are used
        if tunnel.mode == .HOST {
            if p2p.LinkPeerPath(tunnel.link, connection.peer) == .NONE {
                if connection.gone_since == 0 { connection.gone_since = now }
                if now - connection.gone_since > GONE_MS {
                    drop(&connection)
                    continue
                }
            } else {
                connection.gone_since = 0
            }
        }
        pumpSocket(tunnel, &connection, now)
    }
    return
}

@(private)
acceptLocal :: proc(tunnel: ^Tunnel, now: i64) {
    for {
        client, _, accept_error := net.accept_tcp(tunnel.listener)
        if accept_error != nil { return }
        slot: ^Connection = freeSlot(tunnel)
        tunnel.next_id += 1
        if slot == nil || !sendFrame(tunnel, tunnel.peer, .OPEN, tunnel.next_id, now) {
            net.close(client)
            continue
        }
        net.set_blocking(client, false)
        net.set_option(client, .TCP_Nodelay, true)
        slot^ = {active = true, peer = tunnel.peer, id = tunnel.next_id, socket = client}
        tunnel.opened += 1
    }
}

@(private)
openRemote :: proc(tunnel: ^Tunnel, peer: int, id: u16, now: i64) {
    slot: ^Connection = freeSlot(tunnel)
    if slot == nil {
        sendFrame(tunnel, peer, .CLOSE, id, now)
        return
    }
    // A guest that left without a CLOSE (its program ended, its link dropped) leaves its connections here, and the next guest on the same peer slot starts counting ids at 1 again:
    // the new OPEN replaces the old connection of that id, else its data would go to the dead one and the new client would get no answer (found between two computers, joining again and again)
    if stale: ^Connection = find(tunnel, peer, id); stale != nil { drop(stale) }
    socket, dial_error := net.dial_tcp_from_endpoint(tunnel.target)
    if dial_error != nil {
        sendFrame(tunnel, peer, .CLOSE, id, now)
        return
    }
    net.set_blocking(socket, false)
    net.set_option(socket, .TCP_Nodelay, true)
    slot^ = {active = true, peer = peer, id = id, socket = socket}
    tunnel.opened += 1
}

@(private)
pumpSocket :: proc(tunnel: ^Tunnel, connection: ^Connection, now: i64) {
    // what the Link brought: out to the socket
    for connection.out_length > 0 {
        count, send_error := net.send_tcp(connection.socket, connection.out[:connection.out_length])
        if send_error == .Would_Block { break }
        if send_error != nil || count <= 0 {
            sendFrame(tunnel, connection.peer, .CLOSE, connection.id, now)
            drop(connection)
            return
        }
        copy(connection.out[:], connection.out[count:connection.out_length])
        connection.out_length -= count
    }
    if connection.close_after_flush && connection.out_length == 0 {
        drop(connection)
        return
    }
    // what the socket has: into the Link, while the Link has room
    for {
        if connection.frame_length == 0 {
            connection.frame[0], connection.frame[1], connection.frame[2] = u8(FrameKind.DATA), u8(connection.id), u8(connection.id >> 8)
            count, receive_error := net.recv_tcp(connection.socket, connection.frame[3:3 + CHUNK])
            if receive_error == .Would_Block { return }
            if receive_error != nil || count <= 0 {
                sendFrame(tunnel, connection.peer, .CLOSE, connection.id, now)
                drop(connection)
                return
            }
            connection.frame_length = 3 + count
        }
        if !p2p.LinkSend(tunnel.link, connection.peer, connection.frame[:connection.frame_length], true, now) { return }
        tunnel.bytes_out += connection.frame_length - 3
        connection.frame_length = 0
    }
}

// ============================================================ tests

// Two Links on one computer (the loopback addresses), connected the way two programs are: invite, reply, accepted
@(private = "file")
connectLinks :: proc(t: ^testing.T, host: ^p2p.Link, guest: ^p2p.Link, now: ^i64) -> bool {
    p2p.LinkGatherBegin(host, nil, now^)
    p2p.LinkGatherBegin(guest, nil, now^)
    pump(host, guest, nil, nil, now, 3)
    p2p.LinkHost(host, "host")
    text: [p2p.CODE_TEXT_MAX]u8
    invite_text, encoded := p2p.InviteEncode(p2p.LinkMakeInvite(host), text[:])
    invite, decoded := p2p.InviteDecode(invite_text)
    if !encoded || !decoded || !p2p.LinkJoin(guest, invite, "guest", now^) { return false }
    reply_text: [p2p.CODE_TEXT_MAX]u8
    reply_code, reply_encoded := p2p.InviteEncode(p2p.LinkMakeInvite(guest), reply_text[:])
    reply, reply_decoded := p2p.InviteDecode(reply_code)
    if !reply_encoded || !reply_decoded { return false }
    _, accepted := p2p.LinkAcceptReply(host, reply, now^)
    pump(host, guest, nil, nil, now, 60)
    return accepted && p2p.LinkPeerCount(host) == 1 && p2p.LinkPeerCount(guest) == 1
}

@(private = "file")
pump :: proc(host: ^p2p.Link, guest: ^p2p.Link, host_tunnel: ^Tunnel, guest_tunnel: ^Tunnel, now: ^i64, steps: int) {
    for _ in 0 ..< steps {
        now^ += 10
        p2p.LinkUpdate(host, now^)
        p2p.LinkUpdate(guest, now^)
        if host_tunnel != nil { TunnelUpdate(host_tunnel, now^) }
        if guest_tunnel != nil { TunnelUpdate(guest_tunnel, now^) }
        time.sleep(time.Millisecond)
    }
}

// A TCP echo server that is stepped by hand (no thread): accepts, and writes back what it reads
@(private = "file")
Echo :: struct {
    listener: net.TCP_Socket,
    clients: [4]net.TCP_Socket,
    count: int,
}

@(private = "file")
echoStep :: proc(echo: ^Echo) {
    for echo.count < len(echo.clients) {
        client, _, error := net.accept_tcp(echo.listener)
        if error != nil { break }
        net.set_blocking(client, false)
        echo.clients[echo.count] = client
        echo.count += 1
    }
    buffer: [2048]u8
    for i in 0 ..< echo.count {
        count, error := net.recv_tcp(echo.clients[i], buffer[:])
        if error == nil && count > 0 { net.send_tcp(echo.clients[i], buffer[:count]) }
    }
}

@(private = "file")
readAll :: proc(t: ^testing.T, socket: net.TCP_Socket, want: int, host: ^p2p.Link, guest: ^p2p.Link, host_tunnel: ^Tunnel, guest_tunnel: ^Tunnel, echo: ^Echo, now: ^i64) -> []u8 {
    received: [dynamic]u8
    received.allocator = context.temp_allocator
    buffer: [4096]u8
    for deadline := wait_for.DeadlineStart(20); !wait_for.DeadlineExpired(&deadline); {
        pump(host, guest, host_tunnel, guest_tunnel, now, 1)
        echoStep(echo)
        count, error := net.recv_tcp(socket, buffer[:])
        if error == nil && count > 0 { append(&received, ..buffer[:count]) }
        if len(received) >= want { break }
    }
    return received[:]
}

@(test)
test_a_tcp_connection_goes_through_a_p2p_link :: proc(t: ^testing.T) {
    host := new(p2p.Link)
    guest := new(p2p.Link)
    host_tunnel := new(Tunnel)
    guest_tunnel := new(Tunnel)
    defer { free(host); free(guest); free(host_tunnel); free(guest_tunnel) }
    testing.expect(t, p2p.LinkInit(host, {include_loopback = true}))
    testing.expect(t, p2p.LinkInit(guest, {include_loopback = true}))
    defer p2p.LinkClose(host)
    defer p2p.LinkClose(guest)
    now: i64
    if !connectLinks(t, host, guest, &now) { return }

    // the "server" on the host side: an echo
    echo: Echo
    listen_error: net.Network_Error
    echo.listener, listen_error = net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    net.set_blocking(echo.listener, false)
    defer net.close(echo.listener)
    server, _ := net.bound_endpoint(echo.listener)
    TunnelHostInit(host_tunnel, host, server)
    testing.expect(t, TunnelGuestInit(guest_tunnel, guest, 0, 0))
    defer TunnelClose(host_tunnel)
    defer TunnelClose(guest_tunnel)

    // a client of the guest side: 20 000 bytes (many frames) come back unchanged
    client, dial_error := net.dial_tcp_from_endpoint({address = net.IP4_Loopback, port = guest_tunnel.port})
    testing.expect(t, dial_error == nil)
    defer net.close(client)
    net.set_blocking(client, false)
    sent: [20000]u8
    for i in 0 ..< len(sent) { sent[i] = u8(i * 7 + i / 251) }
    offset: int
    received: [dynamic]u8
    received.allocator = context.temp_allocator
    buffer: [4096]u8
    for deadline := wait_for.DeadlineStart(40); !wait_for.DeadlineExpired(&deadline); {
        pump(host, guest, host_tunnel, guest_tunnel, &now, 1)
        echoStep(&echo)
        if offset < len(sent) {
            count, send_error := net.send_tcp(client, sent[offset:min(offset + 3000, len(sent))])
            if send_error == nil { offset += count }
        }
        count, receive_error := net.recv_tcp(client, buffer[:])
        if receive_error == nil && count > 0 { append(&received, ..buffer[:count]) }
        if len(received) >= len(sent) { break }
    }
    testing.expect_value(t, len(received), len(sent))
    same: bool = len(received) == len(sent)
    for i in 0 ..< min(len(received), len(sent)) { if received[i] != sent[i] { same = false } }
    testing.expect(t, same, "the echo is the same bytes in the same order")

    // a second connection at the same time, and the close of the first is seen on the other side
    second, second_error := net.dial_tcp_from_endpoint({address = net.IP4_Loopback, port = guest_tunnel.port})
    testing.expect(t, second_error == nil)
    defer net.close(second)
    net.set_blocking(second, false)
    net.send_tcp(second, transmute([]u8)string("ping"))
    answer: []u8 = readAll(t, second, 4, host, guest, host_tunnel, guest_tunnel, &echo, &now)
    testing.expect_value(t, string(answer), "ping")
    testing.expect_value(t, TunnelConnectionCount(guest_tunnel), 2)
    testing.expect_value(t, TunnelConnectionCount(host_tunnel), 2)
    net.close(client)
    pump(host, guest, host_tunnel, guest_tunnel, &now, 60)
    testing.expect_value(t, TunnelConnectionCount(guest_tunnel), 1)
    testing.expect_value(t, TunnelConnectionCount(host_tunnel), 1)
}

// A guest program that ended without closing its connections and a new one on the same peer slot: the ids start at 1 again, the new connection must not be tied to the old one
@(test)
test_a_new_guest_does_not_inherit_the_connections_of_the_one_that_left :: proc(t: ^testing.T) {
    host := new(p2p.Link)
    guest := new(p2p.Link)
    host_tunnel := new(Tunnel)
    guest_tunnel := new(Tunnel)
    defer { free(host); free(guest); free(host_tunnel); free(guest_tunnel) }
    testing.expect(t, p2p.LinkInit(host, {include_loopback = true}))
    testing.expect(t, p2p.LinkInit(guest, {include_loopback = true}))
    defer p2p.LinkClose(host)
    defer p2p.LinkClose(guest)
    now: i64
    if !connectLinks(t, host, guest, &now) { return }
    echo: Echo
    listen_error: net.Network_Error
    echo.listener, listen_error = net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    net.set_blocking(echo.listener, false)
    defer net.close(echo.listener)
    server, _ := net.bound_endpoint(echo.listener)
    TunnelHostInit(host_tunnel, host, server)
    defer TunnelClose(host_tunnel)

    for round in 0 ..< 3 {
        testing.expect(t, TunnelGuestInit(guest_tunnel, guest, 0, 0))
        guest_tunnel.next_id = 0                  // the worst case: the same ids as the guest before (they are random in a real start)
        client, dial_error := net.dial_tcp_from_endpoint({address = net.IP4_Loopback, port = guest_tunnel.port})
        testing.expect(t, dial_error == nil)
        net.set_blocking(client, false)
        net.send_tcp(client, transmute([]u8)string("hello"))
        answer: []u8 = readAll(t, client, 5, host, guest, host_tunnel, guest_tunnel, &echo, &now)
        testing.expectf(t, string(answer) == "hello", "round %d: the echo comes back through the new connection: %q", round, string(answer))
        // (the dead connection of the guest before would have taken the data: two connections here instead of one)
        testing.expect_value(t, TunnelConnectionCount(host_tunnel), 1)
        // the guest "leaves": its sockets and listener go, no CLOSE frame is sent
        net.close(client)
        guest_tunnel.link = nil                     // a program that is killed says nothing (TunnelClose sends CLOSE frames when it can)
        TunnelClose(guest_tunnel)
        echo.count = min(echo.count, len(echo.clients) - 1)     // the echo has room for the next one
    }

    // the guest program is gone altogether (its link says goodbye): after a while the host lets go of what is left of its connections
    p2p.LinkClose(guest)
    for _ in 0 ..< 800 {
        now += 10
        p2p.LinkUpdate(host, now)
        TunnelUpdate(host_tunnel, now)
        if TunnelConnectionCount(host_tunnel) == 0 { break }
        time.sleep(time.Millisecond)
    }
    testing.expect_value(t, TunnelConnectionCount(host_tunnel), 0)
}

// A guest that ends cleanly tells the host about its connections: the host's ends are gone at once, not after the 5 s of a peer without a path
@(test)
test_a_guest_that_closes_tells_the_host :: proc(t: ^testing.T) {
    host := new(p2p.Link)
    guest := new(p2p.Link)
    host_tunnel := new(Tunnel)
    guest_tunnel := new(Tunnel)
    defer { free(host); free(guest); free(host_tunnel); free(guest_tunnel) }
    testing.expect(t, p2p.LinkInit(host, {include_loopback = true}))
    testing.expect(t, p2p.LinkInit(guest, {include_loopback = true}))
    defer p2p.LinkClose(host)
    defer p2p.LinkClose(guest)
    now: i64
    if !connectLinks(t, host, guest, &now) { return }
    echo: Echo
    listen_error: net.Network_Error
    echo.listener, listen_error = net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    net.set_blocking(echo.listener, false)
    defer net.close(echo.listener)
    server, _ := net.bound_endpoint(echo.listener)
    TunnelHostInit(host_tunnel, host, server)
    defer TunnelClose(host_tunnel)
    testing.expect(t, TunnelGuestInit(guest_tunnel, guest, 0, 0))
    client, dial_error := net.dial_tcp_from_endpoint({address = net.IP4_Loopback, port = guest_tunnel.port})
    testing.expect(t, dial_error == nil)
    net.set_blocking(client, false)
    net.send_tcp(client, transmute([]u8)string("hi"))
    answer: []u8 = readAll(t, client, 2, host, guest, host_tunnel, guest_tunnel, &echo, &now)
    testing.expect_value(t, string(answer), "hi")
    testing.expect_value(t, TunnelConnectionCount(host_tunnel), 1)
    net.close(client)
    TunnelClose(guest_tunnel)
    pump(host, guest, host_tunnel, nil, &now, 30)       // 300 ms of this test's clock, far under the 5 s of a vanished peer
    testing.expect_value(t, TunnelConnectionCount(host_tunnel), 0)
}
