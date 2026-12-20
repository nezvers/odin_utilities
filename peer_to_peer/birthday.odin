package p2p

import "core:net"

// Birthday punching: a symmetric NAT that picks its public ports at random (a new random port per destination) against a NAT that only
// lets in the exact address and port it has sent to (port restricted, mapping independent). Neither side can name the port the symmetric
// NAT will give: guessing a neighbour of the last port (LinkSpray) needs a counting NAT. What helps is the birthday paradox: one side
// opens many sockets, so many random mappings exist at once, and the other side sprays packets at many random ports of the first side's
// address, so many "permissions" exist at once; some pair meets.
//
//     sender  (symmetric, random ports): BIRTHDAY_SOCKETS extra UDP sockets, one PUNCH from each to the peer's public endpoint
//             (one mapping per socket, each with a random public port; the peer's address is the only destination, so the mapping
//             is only used for that).
//     sprayer (mapping independent, port restricted): BIRTHDAY_SPRAY PUNCHes per round to random ports of the sender's address, never
//             the same port twice. A PUNCH to port P is a permission for the source (sender address, P).
//
// A sender packet leaves through the NAT with a random source port Q; it reaches the sprayer's NAT when the sprayer has sent to
// (sender address, Q) already. With S sockets and K ports sprayed (of about 64000) the expected number of meetings is S * K / 64000, so
// 256 sockets and one round (256 ports) give one on average, three rounds (600 ms) make a failure rare. When a PUNCH or PUNCH_ACK arrives
// on extra socket i, the peer is reached through that socket from then on (a route: remote endpoint -> socket), the other sockets are
// closed. The identity of the peer stays the id in the packet, only the transport socket per peer changes.
//
// Traffic: the sender sends BIRTHDAY_SOCKETS small packets every BIRTHDAY_ROUND_MS, the sprayer BIRTHDAY_SPRAY every PUNCH_INTERVAL_MS, for
// at most PUNCH_TIMEOUT_MS (20 s): about 640 and 1280 packets a second of ~50 bytes, 30 to 60 kB/s, only while connecting. The mapping
// table of the sender's router gets 256 entries for 20 s at most (usually closed after 1 s). Random against random, or against a
// counting symmetric NAT, stays unsupported: both sides would need both roles, and a counting NAT is the spray's job (LinkSpray).

BIRTHDAY_SOCKETS :: 256             // extra sockets of the sender
BIRTHDAY_SPRAY :: 256               // ports sprayed per round
BIRTHDAY_ROUND_MS :: 400            // the sender repeats its packets this often (mappings of the sprayer's permissions that were new meanwhile)
BIRTHDAY_PORT_MIN :: 1024           // the ports below are never handed out to an ordinary program

BirthdayRoute :: struct {
    used: bool,
    peer: int,
    to: net.Endpoint,               // the peer's endpoint as the packets of the socket show it
    socket: int,                    // index of the extra socket
}

BirthdayRole :: enum {
    NONE,
    SENDER,
    SPRAYER,
}

Birthday :: struct {
    active: int,                    // sender: peer index + 1 whose punch the extra sockets serve, 0 = none
    opened: [BIRTHDAY_SOCKETS]bool,
    open_count: int,
    send_ms: i64,
    spray_ms: i64,
    spray_peer: int,                // sprayer: peer index + 1 that `sprayed` belongs to
    spray_start_ms: i64,
    sprayed: [1024]u64,             // bit per port (of 65536) already sprayed at that peer
    sprayed_count: int,
    rng: u32,
    routes: [MAX_PEERS]BirthdayRoute,
    punches_sent: int,              // statistics: packets of the sender, packets of the sprayer
    sprays_sent: int,
}

// Picks up to len(ports) distinct ports in BIRTHDAY_PORT_MIN..65535 that are not marked in `seen` yet, marks them, returns how many it found
// (fewer only when the range is nearly used up). `state` is the generator (any nonzero start; xorshift32, so a seed gives the same ports).
BirthdayPickPorts :: proc(seen: []u64, state: ^u32, ports: []int) -> int {
    assert(len(seen) >= 1024)
    if state^ == 0 {
        state^ = 0x9E3779B9
    }
    count: int
    attempts: int
    for count < len(ports) && attempts < len(ports) * 8 {
        attempts += 1
        x: u32 = state^
        x ~= x << 13
        x ~= x >> 17
        x ~= x << 5
        state^ = x
        port: int = BIRTHDAY_PORT_MIN + int(x % u32(65536 - BIRTHDAY_PORT_MIN))
        word: int = port >> 6
        bit: u64 = u64(1) << u32(port & 63)
        if seen[word] & bit != 0 {
            continue
        }
        seen[word] |= bit
        ports[count] = port
        count += 1
    }
    return count
}

BirthdayRouteSet :: proc(birthday: ^Birthday, peer: int, to: net.Endpoint, socket: int) {
    for &route in birthday.routes {
        if route.used && route.peer == peer {
            route = {used = true, peer = peer, to = to, socket = socket}
            return
        }
    }
    for &route in birthday.routes {
        if !route.used {
            route = {used = true, peer = peer, to = to, socket = socket}
            return
        }
    }
}

BirthdayRouteFind :: proc(birthday: ^Birthday, to: net.Endpoint) -> (socket: int, ok: bool) {
    for &route in birthday.routes {
        if route.used && route.to == to {
            return route.socket, true
        }
    }
    return
}

// ---------------------------------------------------------------------------------------------------------------- the extra sockets

// The sockets come from the platform (link_socket.odin) or from the transport of a test: a Transport that has `send` but no
// `extra_open` has no extra sockets, and a browser has none either.
@(private)
LinkExtraOpen :: proc(link: ^Link, index: int) -> bool {
    if link.transport.send != nil {
        return link.transport.extra_open != nil && link.transport.extra_open(link.transport.user, index)
    }
    return LinkSocketExtraOpen(link, index)
}

@(private)
LinkExtraClose :: proc(link: ^Link, index: int) {
    if link.transport.send != nil {
        if link.transport.extra_close != nil {
            link.transport.extra_close(link.transport.user, index)
        }
        return
    }
    LinkSocketExtraClose(link, index)
}

@(private)
LinkExtraSend :: proc(link: ^Link, index: int, to: net.Endpoint, data: []byte) {
    if link.transport.send != nil {
        if link.transport.extra_send != nil {
            link.transport.extra_send(link.transport.user, index, to, data)
        }
        return
    }
    LinkSocketExtraSend(link, index, to, data)
}

@(private)
LinkExtraRead :: proc(link: ^Link, index: int) -> (length: int, from: net.Endpoint) {
    if link.transport.send != nil {
        if link.transport.extra_receive != nil {
            ok: bool
            length, from, ok = link.transport.extra_receive(link.transport.user, index, link.datagram[:])
            return length if ok else 0, from
        }
        return 0, from
    }
    return LinkSocketExtraRead(link, index)
}

// ---------------------------------------------------------------------------------------------------------------- the punch

@(private)
LinkBirthdayRole :: proc(link: ^Link, peer: ^Peer) -> BirthdayRole {
    if link.config.relay_only || link.config.derp_only || peer.state != .PUNCHING && !(peer.state == .CONNECTED && peer.via_relay) {
        return .NONE
    }
    // the peer's filter is the reason: with an address restricted or open one the ordinary punch works
    peer_strict: bool = peer.nat_filtering == .PORT || peer.nat_filtering == .UNKNOWN
    own_strict: bool = link.nat_filtering == .PORT || link.nat_filtering == .UNKNOWN
    if link.nat_mapping == .DEPENDENT && link.nat_port_delta == 0 && peer.nat_mapping == .INDEPENDENT && peer_strict {
        return .SENDER
    }
    if link.nat_mapping == .INDEPENDENT && own_strict && peer.nat_mapping == .DEPENDENT && peer.port_delta == 0 {
        return .SPRAYER
    }
    return .NONE
}

// The first public IPv4 address of the peer's candidates (the one a symmetric NAT shows, or the one to spray at).
@(private)
BirthdayTarget :: proc(peer: ^Peer) -> (endpoint: net.Endpoint, ok: bool) {
    for c in 0 ..< peer.candidate_count {
        if _, is_ip4 := peer.candidates[c].address.(net.IP4_Address); is_ip4 && IsPublicAddress(peer.candidates[c].address) && !IsMailboxEndpoint(peer.candidates[c]) {
            return peer.candidates[c], true
        }
    }
    return
}

// Called every update for a peer that is being punched (or reached through a relay and trying the direct path): does what the role asks, on
// its own timers.
@(private)
LinkBirthdayRound :: proc(link: ^Link, index: int, peer: ^Peer, now_ms: i64) {
    birthday: ^Birthday = &link.birthday
    switch LinkBirthdayRole(link, peer) {
    case .NONE:
    case .SENDER:
        if birthday.active != 0 && birthday.active != index + 1 {
            return                  // one peer at a time
        }
        target, ok := BirthdayTarget(peer)
        if !ok || now_ms - birthday.send_ms < BIRTHDAY_ROUND_MS {
            return
        }
        for &route in birthday.routes {
            if route.used && route.peer == index {
                return              // already reached through one of the sockets
            }
        }
        birthday.send_ms = now_ms
        birthday.active = index + 1
        packet: [PACKET_HEADER + PACKET_CRYPTO + PACKET_EXTRA + 16]byte
        for i in 0 ..< BIRTHDAY_SOCKETS {
            if !birthday.opened[i] {
                if !LinkExtraOpen(link, i) {
                    break           // the platform has no more (descriptors, a browser): the ones that opened are enough, asked again next round
                }
                birthday.opened[i] = true
                birthday.open_count += 1
            }
            length: int = PeerSeal(link, peer, .PUNCH, nil, nil, packet[:])
            LinkExtraSend(link, i, target, packet[:length])
            birthday.punches_sent += 1
        }
    case .SPRAYER:
        if now_ms - birthday.spray_ms < PUNCH_INTERVAL_MS {
            return
        }
        target, ok := BirthdayTarget(peer)
        if !ok {
            return
        }
        birthday.spray_ms = now_ms
        if birthday.spray_peer != index + 1 || birthday.spray_start_ms != peer.punch_start_ms {
            birthday.sprayed = {}
            birthday.sprayed_count = 0
            birthday.spray_peer = index + 1
            birthday.spray_start_ms = peer.punch_start_ms
            if birthday.rng == 0 {
                birthday.rng = link.id | 1
            }
        }
        ports: [BIRTHDAY_SPRAY]int
        count: int = BirthdayPickPorts(birthday.sprayed[:], &birthday.rng, ports[:])
        birthday.sprayed_count += count
        for k in 0 ..< count {
            LinkSendPacket(link, peer, {address = target.address, port = ports[k]}, .PUNCH, nil)
            birthday.sprays_sent += 1
        }
    }
}

// A PUNCH or PUNCH_ACK came in on extra socket `link.rx_socket - 1` from `from`: that socket is the route to the peer from now on.
@(private)
LinkBirthdayAdopt :: proc(link: ^Link, index: int, from: net.Endpoint) {
    birthday: ^Birthday = &link.birthday
    socket: int = link.rx_socket - 1
    if birthday.active != index + 1 || socket < 0 || socket >= BIRTHDAY_SOCKETS {
        return
    }
    BirthdayRouteSet(birthday, index, from, socket)
    birthday.active = 0
    for i in 0 ..< BIRTHDAY_SOCKETS {
        if i != socket && birthday.opened[i] {
            LinkExtraClose(link, i)
            birthday.opened[i] = false
            birthday.open_count -= 1
        }
    }
}

// Every update: the datagrams that arrived on the extra sockets, and the sockets of a punch that is over.
@(private)
LinkBirthdayUpdate :: proc(link: ^Link, now_ms: i64) {
    birthday: ^Birthday = &link.birthday
    if birthday.open_count == 0 {
        return
    }
    // a sender whose peer connected another way, failed or went: nothing to wait for
    if birthday.active != 0 {
        peer: ^Peer = &link.peers[birthday.active - 1]
        if LinkBirthdayRole(link, peer) != .SENDER {
            birthday.active = 0
        }
    }
    for i in 0 ..< BIRTHDAY_SOCKETS {
        if !birthday.opened[i] {
            continue
        }
        kept: bool
        for &route in birthday.routes {
            if route.used && route.socket == i {
                if link.peers[route.peer].state == .CONNECTED {
                    kept = true
                } else {
                    route.used = false
                }
            }
        }
        if birthday.active == 0 && !kept {
            LinkExtraClose(link, i)
            birthday.opened[i] = false
            birthday.open_count -= 1
            continue
        }
        for _ in 0 ..< DATAGRAMS_PER_UPDATE {
            length, from := LinkExtraRead(link, i)
            if length <= 0 {
                break
            }
            if LinkDropped(link) {
                continue
            }
            link.rx_socket = i + 1
            LinkHandleDatagram(link, from, link.datagram[:length], now_ms)
            link.rx_socket = 0
        }
    }
}

@(private)
LinkBirthdayClose :: proc(link: ^Link) {
    for i in 0 ..< BIRTHDAY_SOCKETS {
        if link.birthday.opened[i] {
            LinkExtraClose(link, i)
            link.birthday.opened[i] = false
        }
    }
    link.birthday.open_count = 0
    link.birthday.active = 0
    link.birthday.routes = {}
}
