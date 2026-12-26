#+build !js
package relay_link

// A `p2p.Link` that talks through the standalone relay (peer_to_peer/relay) instead of the open internet: the relay carries the datagrams of the Link between the host and each
// guest (a star, as the relay is), so everything built on a Link, the rollback game first, runs through it unchanged: the sealed packets, the reliable channel, the lanes, repairs.
// The relay sees sealed datagrams and nothing else.
//
// How it connects: the client is a relay host or guest (the room is made over the relay's HTTP API, `relay_client.js` or `RelayCreateRoom`), the Link runs on a `Transport` whose
// "addresses" are made up (`HostEndpoint`, `GuestEndpoint(slot)`), and the two Link invites that the Link needs to find each other travel as the first relay messages: the host sends
// its own with the slot it gave the guest, the guest answers with its reply. After that the datagrams flow ([KIND_DATAGRAM][bytes]) and the Link punches, connects and carries on.
//
//   host:  ClientOpenHost(client, link, address, port, room, host_secret, config); every frame ClientUpdate(client, link, now), LinkUpdate(link, now)
//   guest: ClientOpenGuest(client, link, address, port, room, client_secret, config); the same
//
// Datagrams that do not fit the output buffer are dropped (the Link resends what matters), as a UDP socket would. A relay connection that ends is a silent peer for the Link: the peer
// is lost after SILENCE_MS unless the client reconnects first (ClientUpdate dials again every RECONNECT_MS; a guest says KIND_RESUME and its slot).
//
// Limits: IPv4 relay address, a blocking connect, the first guest message of a slot is its invite reply (a program that sends datagrams before it has been greeted loses them),
// at most p2p.MAX_PEERS guests, the relay's FRAME_MAX bounds a datagram (the Link keeps them under 1200 bytes).

import "core:net"
import p2p "../"
import relay "../relay"

KIND_INVITE :: u8(1)                          // [KIND_INVITE][slot u8][invite text]: host to guest "you are slot n, this is my code"; guest to host: [KIND_INVITE][0][reply text]
KIND_RESUME :: u8(3)                          // [KIND_RESUME][slot u8]: a guest that came back on a new relay connection says which slot it was (the host rebinds it)
KIND_DATAGRAM :: u8(2)                        // [KIND_DATAGRAM][bytes of a Link datagram]
INBOX :: 64                                   // datagrams waiting for the Link
RECONNECT_MS :: 1000                          // between two tries to reach the relay again
DETACHED_MS :: 60_000                         // host: a guest slot whose relay connection is gone is kept this long for a return
OUT_SIZE :: 64 * 1024
IN_SIZE :: 4096

Datagram :: struct {
    slot:   u8,
    length: u16,
    data:   [relay.FRAME_MAX]u8,
}

Slot :: struct {
    used:     bool,                           // host: a relay guest sits here
    relay_id: u32,
    greeted:  bool,                           // got the host's invite
    linked:   bool,                           // its reply was handed to the Link
    attached: bool,                           // relay_id is a live connection (a linked slot may be detached for a while)
    detached_ms: i64,
}

Client :: struct {
    socket:        net.TCP_Socket,
    is_host:       bool,
    open:          bool,
    authenticated: bool,
    closed:        bool,                      // the relay ended the connection
    stopped:       bool,                      // ClientClose: no more reconnecting
    auth_failed:   bool,                      // the relay refused the secret (the room was handed over): no new tries until ClientSetSecret
    reconnects:    int,                       // how many times the relay connection was made again
    now_ms:        i64,
    next_try_ms:   i64,
    address:       net.IP4_Address,
    port:          int,
    room:          [relay.NAME_MAX]u8,
    room_length:   int,
    secret:        relay.Secret,
    in_length:     int,
    out_length:    int,
    slots:         [p2p.MAX_PEERS]Slot,
    my_slot:       int,                       // guest: the slot the host gave
    invite:        [p2p.CODE_TEXT_MAX]u8,     // host: its own code, sent to every guest that comes
    invite_length: int,
    reply:         [p2p.MAX_PEERS][p2p.CODE_TEXT_MAX]u8,     // host: the guests' replies, until the Link took them
    reply_length:  [p2p.MAX_PEERS]int,
    hello:         [p2p.CODE_TEXT_MAX]u8,     // guest: the host's code
    hello_length:  int,
    inbox:         [INBOX]Datagram,
    inbox_head:    int,
    inbox_count:   int,
    input:         [IN_SIZE]u8,
    output:        [OUT_SIZE]u8,
}

// The made up places of the star: the host is one, every guest slot another. They only have to be unique and the same at both ends.
HostEndpoint :: proc() -> net.Endpoint {
    return {address = net.IP4_Address{10, 99, 0, 1}, port = 7000}
}

GuestEndpoint :: proc(slot: int) -> net.Endpoint {
    return {address = net.IP4_Address{10, 99, 1, u8(slot + 1)}, port = 7001}
}

// The client of a room as its host: connects, logs in with the host secret and makes the Link ready to host
ClientOpenHost :: proc(client: ^Client, link: ^p2p.Link, address: net.IP4_Address, port: int, room: string, host_secret: relay.Secret, config: p2p.LinkConfig = {}) -> bool {
    if !connect(client, link, address, port, room, host_secret, config, true) { return false }
    p2p.LinkAddCandidate(link, HostEndpoint())
    p2p.LinkHost(link, "host")
    text, ok := p2p.InviteEncode(p2p.LinkMakeInvite(link), client.invite[:])
    client.invite_length = len(text) if ok else 0
    return ok
}

// The client of a room as a guest. The Link joins when the host's code arrives (`ClientUpdate`).
ClientOpenGuest :: proc(client: ^Client, link: ^p2p.Link, address: net.IP4_Address, port: int, room: string, client_secret: relay.Secret, config: p2p.LinkConfig = {}) -> bool {
    return connect(client, link, address, port, room, client_secret, config, false)
}

// A guest whose host is gone for good and that stays in the room: its relay connection keeps (the relay holds it as a waiting guest until a new host logs in), `link` is a NEW Link
// that will meet the new host (its greeting arrives as the first one again) and `client_secret` the room's secret after the handoff (`HttpJoin` or the claim's answer) for a
// later reconnect.
ClientAttach :: proc(client: ^Client, link: ^p2p.Link, client_secret: relay.Secret, config: p2p.LinkConfig = {}) {
    assert(!client.is_host)
    transport: p2p.Transport = {user = client, send = transport_send, receive = transport_receive}
    p2p.LinkInitTransport(link, transport, 7001, config)
    p2p.LinkAddCandidate(link, GuestEndpoint(0))
    client.secret, client.auth_failed = client_secret, false
    client.hello_length, client.my_slot = 0, 0
    client.inbox_head, client.inbox_count = 0, 0
    // A connection that is still open (the room changed hands while the host was there, so the relay never cut it) is dialled again: the new host's greeting for it was
    // sent before this Link existed, a new login makes the relay announce the guest again.
    if client.open {
        connection_lost(client)
        client.next_try_ms = client.now_ms
    }
}

// The room's secret changed (a handoff): `HttpJoin` gives the new one for a guest. The next reconnect uses it.
ClientSetSecret :: proc(client: ^Client, secret: relay.Secret) {
    client.secret, client.auth_failed = secret, false
}

ClientClose :: proc(client: ^Client) {
    if client.open { net.close(client.socket) }
    client.open, client.stopped = false, true
}

@(private)
connect :: proc(client: ^Client, link: ^p2p.Link, address: net.IP4_Address, port: int, room: string, secret: relay.Secret, config: p2p.LinkConfig, is_host: bool) -> bool {
    client^ = {}
    client.address, client.port, client.is_host, client.secret = address, port, is_host, secret
    client.room_length = copy(client.room[:], room)
    if !dial(client) { return false }
    transport: p2p.Transport = {user = client, send = transport_send, receive = transport_receive}
    p2p.LinkInitTransport(link, transport, 7000 if is_host else 7001, config)
    if !is_host { p2p.LinkAddCandidate(link, GuestEndpoint(0)) }       // replaced when the host says which slot this is
    return true
}

// Opens the connection and queues the login; also the reconnect
@(private)
dial :: proc(client: ^Client) -> bool {
    socket, error := net.dial_tcp_from_endpoint({address = client.address, port = client.port})
    if error != nil { return false }
    net.set_blocking(socket, false)
    client.socket, client.open, client.closed, client.authenticated = socket, true, false, false
    client.in_length, client.out_length = 0, 0
    message: [2 + relay.NAME_MAX + relay.SECRET_LENGTH]u8
    message[0], message[1] = relay.AUTH, u8(client.room_length)
    copy(message[2:], client.room[:client.room_length])
    secret: relay.Secret = client.secret
    copy(message[2 + client.room_length:], secret[:])
    queue(client, message[:2 + client.room_length + relay.SECRET_LENGTH])
    return true
}

// The relay connection is gone: forget it, and for a host keep what a return needs. The Link sees silence meanwhile and resends what matters.
@(private)
connection_lost :: proc(client: ^Client) {
    net.close(client.socket)
    client.open, client.authenticated = false, false
    client.next_try_ms = client.now_ms + RECONNECT_MS
    if !client.is_host { return }
    for &slot in client.slots {
        if !slot.used { continue }
        if !slot.linked { slot = {}; continue }
        slot.attached, slot.detached_ms = false, client.now_ms
    }
}

// Read what the relay said, write what is queued, and take the steps of the connecting: the host sends its code to a new guest and gives the Link the replies, the guest joins the
// host's code and answers. Call it every frame before `LinkUpdate`.
ClientUpdate :: proc(client: ^Client, link: ^p2p.Link, now_ms: i64) {
    client.now_ms = now_ms
    if client.stopped { return }
    if client.open && client.closed { connection_lost(client) }
    if !client.open {
        if now_ms < client.next_try_ms || client.auth_failed { return }
        if dial(client) { client.reconnects += 1 } else { client.next_try_ms = now_ms + RECONNECT_MS; return }
    }
    for client.in_length < IN_SIZE && !client.closed {
        count, error := net.recv_tcp(client.socket, client.input[client.in_length:])
        if error != nil || count == 0 {
            if error == nil || (error != net.TCP_Recv_Error.Would_Block && error != net.TCP_Recv_Error.Timeout) { client.closed = true }
            break
        }
        client.in_length += count
        take_frames(client)
    }
    if client.is_host { host_steps(client, link, now_ms) } else { guest_steps(client, link, now_ms) }
    flush(client)
}

@(private)
take_frames :: proc(client: ^Client) {
    for client.in_length >= 2 {
        length: int = int(client.input[0]) | int(client.input[1]) << 8
        if length == 0 || length > relay.FRAME_MAX { client.closed = true; return }
        if client.in_length < 2 + length { return }
        handle(client, client.input[2:2 + length])
        copy(client.input[:], client.input[2 + length:client.in_length])
        client.in_length -= 2 + length
    }
}

@(private)
handle :: proc(client: ^Client, message: []u8) {
    if !client.authenticated {
        switch relay.Server(message[0]) {
        case .AUTHENTICATED: client.authenticated = true
        case .AUTHENTICATION_FAILED: client.closed, client.auth_failed = true, true
        case .CLIENT_CONNECTED, .CLIENT_DISCONNECTED, .CLIENT_DATA:
        }
        // a host may be told of guests in the same read as its own authentication
        if !client.authenticated { return }
        if relay.Server(message[0]) == .AUTHENTICATED { return }
    }
    if !client.is_host {
        if len(message) >= 2 { guest_message(client, message) }
        return
    }
    if len(message) < 5 { return }
    id: u32 = get_u32(message[1:])
    #partial switch relay.Server(message[0]) {
    case .CLIENT_CONNECTED:
        for &slot in client.slots {
            if slot.used && slot.relay_id == id {       // the same guest announced again (the host came back)
                slot.attached = true
                return
            }
        }
        for &slot in client.slots {
            if !slot.used {
                slot = {used = true, relay_id = id, attached = true}
                return
            }
        }
        // no slot left: the guest is not answered and the Link never meets it; kicking it is the relay's job (MAX_GUESTS)
    case .CLIENT_DISCONNECTED:
        for &slot in client.slots {
            if !slot.used || slot.relay_id != id { continue }
            if slot.linked { slot.attached, slot.detached_ms = false, client.now_ms } else { slot = {} }     // a linked guest may come back (KIND_RESUME)
        }
    case .CLIENT_DATA:
        slot_index: int = -1
        for slot, i in client.slots {
            if slot.used && slot.attached && slot.relay_id == id { slot_index = i }
        }
        if slot_index < 0 || len(message) < 7 { return }
        switch message[5] {
        case KIND_INVITE:
            text: []u8 = message[7:]
            if len(text) <= p2p.CODE_TEXT_MAX {
                client.reply_length[slot_index] = copy(client.reply[slot_index][:], text)
            }
        case KIND_RESUME:
            old: int = int(message[6])
            if old < p2p.MAX_PEERS && old != slot_index && client.slots[old].used && client.slots[old].linked && !client.slots[old].attached && !client.slots[slot_index].linked {
                client.slots[old].relay_id, client.slots[old].attached = id, true
                client.slots[slot_index] = {}
            }
        case KIND_DATAGRAM:
            inbox_push(client, u8(slot_index), message[6:])
        }
    }
}

@(private)
guest_message :: proc(client: ^Client, message: []u8) {
    switch message[0] {
    case KIND_INVITE:
        if client.hello_length > 0 {                 // greeted again: the relay connection is new, say who we are
            queue(client, {KIND_RESUME, u8(client.my_slot)})
        } else if len(message) >= 3 && len(message) - 2 <= p2p.CODE_TEXT_MAX {
            client.my_slot = int(message[1])
            client.hello_length = copy(client.hello[:], message[2:])
        }
    case KIND_DATAGRAM:
        inbox_push(client, 0, message[1:])
    }
}

@(private)
inbox_push :: proc(client: ^Client, slot: u8, data: []u8) {
    if client.inbox_count >= INBOX || len(data) > relay.FRAME_MAX { return }       // a full inbox drops, as a socket buffer would
    entry: ^Datagram = &client.inbox[(client.inbox_head + client.inbox_count) % INBOX]
    entry.slot, entry.length = slot, u16(len(data))
    copy(entry.data[:], data)
    client.inbox_count += 1
}

@(private)
host_steps :: proc(client: ^Client, link: ^p2p.Link, now_ms: i64) {
    for &slot, i in client.slots {
        if slot.used && slot.linked && !slot.attached && now_ms - slot.detached_ms > DETACHED_MS { slot = {} }
        if !slot.used || !client.authenticated { continue }
        if !slot.greeted && client.invite_length > 0 {
            message: [3 + p2p.CODE_TEXT_MAX]u8
            message[0], message[1] = u8(relay.Host.SEND_ONE), 0
            put_u32(message[1:], slot.relay_id)
            message[5], message[6] = KIND_INVITE, u8(i)
            n: int = 7 + copy(message[7:], client.invite[:client.invite_length])
            queue(client, message[:n])
            slot.greeted = true
        }
        if slot.greeted && !slot.linked && client.reply_length[i] > 0 {
            invite, ok := p2p.InviteDecode(string(client.reply[i][:client.reply_length[i]]))
            if ok {
                p2p.LinkAcceptReply(link, invite, now_ms)
                slot.linked = true
            }
        }
    }
}

@(private)
guest_steps :: proc(client: ^Client, link: ^p2p.Link, now_ms: i64) {
    if client.hello_length == 0 || link.role != .NONE { return }
    invite, ok := p2p.InviteDecode(string(client.hello[:client.hello_length]))
    if !ok { client.closed = true; return }
    // this end's made up place is the one the host will send to: its slot
    link.candidate_count = 0
    p2p.LinkAddCandidate(link, GuestEndpoint(client.my_slot))
    if !p2p.LinkJoin(link, invite, "guest", now_ms) { client.closed = true; return }
    reply: [1 + 1 + p2p.CODE_TEXT_MAX]u8
    reply[0], reply[1] = KIND_INVITE, u8(client.my_slot)
    text, text_ok := p2p.InviteEncode(p2p.LinkMakeInvite(link), reply[2:])
    if text_ok { queue(client, reply[:2 + len(text)]) }
}

// ---- the output: frames [length u16 LE][message]

@(private)
queue :: proc(client: ^Client, message: []u8) -> bool {
    if len(message) == 0 || len(message) > relay.FRAME_MAX || client.out_length + 2 + len(message) > OUT_SIZE { return false }
    client.output[client.out_length], client.output[client.out_length + 1] = u8(len(message)), u8(len(message) >> 8)
    copy(client.output[client.out_length + 2:], message)
    client.out_length += 2 + len(message)
    return true
}

@(private)
flush :: proc(client: ^Client) {
    for client.out_length > 0 {
        count, error := net.send_tcp(client.socket, client.output[:client.out_length])
        if error != nil || count <= 0 {
            if error != nil && error != net.TCP_Send_Error.Would_Block { client.closed = true }
            return
        }
        copy(client.output[:], client.output[count:client.out_length])
        client.out_length -= count
    }
}

// ---- the Transport of the Link

@(private)
transport_send :: proc(user: rawptr, to: net.Endpoint, data: []byte) {
    client: ^Client = cast(^Client)user
    if !client.open || !client.authenticated || len(data) == 0 || 6 + len(data) > relay.FRAME_MAX { return }
    message: [relay.FRAME_MAX]u8
    if client.is_host {
        slot: int = -1
        for i in 0 ..< p2p.MAX_PEERS {
            if client.slots[i].used && GuestEndpoint(i) == to { slot = i }
        }
        if slot < 0 || !client.slots[slot].linked || !client.slots[slot].attached { return }
        message[0] = u8(relay.Host.SEND_ONE)
        put_u32(message[1:], client.slots[slot].relay_id)
        message[5] = KIND_DATAGRAM
        n: int = 6 + copy(message[6:], data)
        queue(client, message[:n])
        return
    }
    message[0] = KIND_DATAGRAM
    n: int = 1 + copy(message[1:], data)
    queue(client, message[:n])
}

@(private)
transport_receive :: proc(user: rawptr, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool) {
    client: ^Client = cast(^Client)user
    if client.inbox_count == 0 { return 0, {}, false }
    entry: ^Datagram = &client.inbox[client.inbox_head]
    client.inbox_head = (client.inbox_head + 1) % INBOX
    client.inbox_count -= 1
    length = copy(buffer, entry.data[:entry.length])
    from = GuestEndpoint(int(entry.slot)) if client.is_host else HostEndpoint()
    return length, from, true
}

@(private)
get_u32 :: proc(data: []u8) -> u32 {
    return u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16 | u32(data[3]) << 24
}

@(private)
put_u32 :: proc(out: []u8, value: u32) {
    out[0], out[1], out[2], out[3] = u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24)
}
