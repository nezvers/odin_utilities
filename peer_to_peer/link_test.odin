#+build !js
package p2p

import "core:fmt"
import "core:net"
import "core:slice"
import "core:testing"
import "core:time"

// ============================================================ tests

@(private = "file")
TestPump :: proc(a: ^Link, b: ^Link, now: ^i64, steps: int, fake_stun: net.UDP_Socket = {}) {
    buffer: [64]byte
    for _ in 0 ..< steps {
        now^ += 10
        if fake_stun != {} {
            // a STUN server in a few lines: answer with the address the request came from
            for {
                length, from, error := net.recv_udp(fake_stun, buffer[:])
                if error != nil || length < STUN_HEADER_SIZE {
                    break
                }
                response: [32]byte
                PutU16BE(response[0:], STUN_BINDING_SUCCESS)
                PutU16BE(response[2:], 12)
                PutU32BE(response[4:], STUN_MAGIC)
                copy(response[8:20], buffer[8:20])
                PutU16BE(response[20:], STUN_ATTR_XOR_MAPPED)
                PutU16BE(response[22:], 8)
                response[25] = 1
                PutU16BE(response[26:], u16(from.port) ~ u16(STUN_MAGIC >> 16))
                ip: net.IP4_Address = from.address.(net.IP4_Address)
                for i in 0 ..< 4 {
                    response[28 + i] = ip[i] ~ byte(STUN_MAGIC >> u32(24 - 8 * i))
                }
                net.send_udp(fake_stun, response[:], from)
            }
        }
        LinkUpdate(a, now^)
        LinkUpdate(b, now^)
        // the fake clock is the protocol time, but loopback datagrams still need a moment of real time to arrive
        time.sleep(time.Millisecond)
    }
}

@(test)
LinkGatherStunTest :: proc(t: ^testing.T) {
    server, make_error := net.make_unbound_udp_socket(.IP4)
    testing.expect(t, make_error == nil)
    defer net.close(server)
    testing.expect(t, net.bind(server, {address = net.IP4_Loopback, port = 0}) == nil)
    testing.expect(t, net.set_blocking(server, false) == nil)
    server_endpoint, _ := net.bound_endpoint(server)

    link := new(Link)

    defer free(link)
    other := new(Link)
    defer free(other)
    testing.expect(t, LinkInit(link, {loopback_only = true}))
    testing.expect(t, LinkInit(other, {loopback_only = true}))
    defer LinkClose(link)
    defer LinkClose(other)

    now: i64
    LinkGatherBegin(link, {server_endpoint}, now)
    testing.expect(t, !LinkGathered(link))
    TestPump(link, other, &now, 20, server)
    testing.expect(t, LinkGathered(link))

    // the server saw the loopback address of this socket: it is the first candidate (the "public" one)
    testing.expect(t, link.candidate_count >= 1)
    testing.expect_value(t, link.candidates[0], net.Endpoint{address = net.IP4_Loopback, port = link.local_port})
    // one server answered: not enough to judge the NAT
    testing.expect_value(t, link.nat_mapping, NatMapping.UNKNOWN)
    event, has_event := LinkPollEvent(link)
    testing.expect(t, has_event && event.kind == .GATHERED)
}

// Two links, codes passed as text like two people would.
@(private = "file")
TestConnect :: proc(t: ^testing.T, host: ^Link, guest: ^Link, now: ^i64) -> bool {
    LinkGatherBegin(host, nil, now^)
    LinkGatherBegin(guest, nil, now^)
    TestPump(host, guest, now, 2)
    testing.expect(t, LinkGathered(host) && LinkGathered(guest))

    LinkHost(host, "Host")
    text: [CODE_TEXT_MAX]byte
    invite_text, ok := InviteEncode(LinkMakeInvite(host), text[:])
    testing.expect(t, ok)

    invite, invite_ok := InviteDecode(invite_text)
    testing.expect(t, invite_ok)
    testing.expect(t, LinkJoin(guest, invite, "Guest", now^))
    reply_text: [CODE_TEXT_MAX]byte
    reply_code, reply_ok := InviteEncode(LinkMakeInvite(guest), reply_text[:])
    testing.expect(t, reply_ok)

    reply, reply_decoded := InviteDecode(reply_code)
    testing.expect(t, reply_decoded)
    peer, accepted := LinkAcceptReply(host, reply, now^)
    testing.expect(t, accepted)
    again, again_ok := LinkAcceptReply(host, reply, now^)
    testing.expect(t, again_ok && again == peer)

    TestPump(host, guest, now, 50)
    testing.expect_value(t, LinkPeerCount(host), 1)
    testing.expect_value(t, LinkPeerCount(guest), 1)
    testing.expect_value(t, LinkPeerName(host, peer), "Guest")
    testing.expect_value(t, LinkPeerName(guest, 0), "Host")
    return LinkPeerCount(host) == 1 && LinkPeerCount(guest) == 1
}

// Sealing without any socket: two Links that only hold ids, a secret and one peer each.
@(test)
LinkSealTest :: proc(t: ^testing.T) {
    a := new(Link)
    b := new(Link)
    other := new(Link)
    defer free(a)
    defer free(b)
    defer free(other)
    a.id = 5
    b.id = 9
    other.id = 9
    for i in 0 ..< SECRET_SIZE {
        a.secret[i] = u8(i + 1)
        b.secret[i] = u8(i + 1)
        other.secret[i] = u8(i + 100)                                // a stranger that does not have the code
    }
    // field by field: a whole Peer built on the stack is too large for it
    a.peers[0].state, a.peers[0].id = .CONNECTED, b.id
    b.peers[0].state, b.peers[0].id = .CONNECTED, a.id
    other.peers[0].state, other.peers[0].id = .CONNECTED, a.id
    PeerKeyMake(a, &a.peers[0])
    PeerKeyMake(b, &b.peers[0])
    PeerKeyMake(other, &other.peers[0])
    testing.expect(t, a.peers[0].key == b.peers[0].key)
    testing.expect(t, a.peers[0].key != other.peers[0].key)

    datagram: [PACKET_HEADER + PACKET_CRYPTO + PACKET_EXTRA + MAX_PAYLOAD]byte
    plain: [1 + PACKET_EXTRA + MAX_PAYLOAD]byte
    secret_text: string = "attack at dawn"
    length: int = PeerSeal(a, &a.peers[0], .DATA, transmute([]byte)secret_text, nil, datagram[:])
    testing.expect(t, !contains(datagram[:length], transmute([]byte)secret_text))      // not readable on the wire

    // the intended receiver opens it once, and only once (a replay is refused)
    opened: int = PeerOpen(b, &b.peers[0], datagram[:length], plain[:])
    testing.expect_value(t, opened, 1 + len(secret_text))
    testing.expect_value(t, string(plain[1:opened]), secret_text)
    testing.expect_value(t, PeerOpen(b, &b.peers[0], datagram[:length], plain[:]), 0)

    // a bit flipped anywhere after the header: refused. The kind in the header is not covered by the tag, but the kind inside is.
    for position in PACKET_HEADER ..< length {
        copy_of: [PACKET_HEADER + PACKET_CRYPTO + PACKET_EXTRA + MAX_PAYLOAD]byte = datagram
        copy_of[position] ~= 1
        fresh := PeerOpen(b, &b.peers[0], copy_of[:length], plain[:])
        testing.expect_value(t, fresh, 0)
    }

    // the one that does not hold the code cannot make a packet that opens, and cannot open ours
    forged: int = PeerSeal(other, &other.peers[0], .DATA, transmute([]byte)secret_text, nil, datagram[:])
    testing.expect_value(t, PeerOpen(b, &b.peers[0], datagram[:forged], plain[:]), 0)
    mine: int = PeerSeal(a, &a.peers[0], .DATA, transmute([]byte)secret_text, nil, datagram[:])
    testing.expect_value(t, PeerOpen(other, &other.peers[0], datagram[:mine], plain[:]), 0)
    // our own packet sent back to us is not accepted either (the direction is part of the nonce)
    testing.expect_value(t, PeerOpen(a, &a.peers[0], datagram[:mine], plain[:]), 0)

    // the replay window: out of order inside it is fine, once each (a whole send window may arrive shuffled); far behind is refused
    testing.expect(t, REPLAY_BITS >= 4 * WINDOW)
    b.peers[0].recv_any = false
    open_counter :: proc(a, b: ^Link, counter: u64) -> bool {
        packet: [PACKET_HEADER + PACKET_CRYPTO + PACKET_EXTRA + 16]byte
        plain: [1 + PACKET_EXTRA + MAX_PAYLOAD]byte
        a.peers[0].send_counter = counter
        length: int = PeerSeal(a, &a.peers[0], .DATA, nil, nil, packet[:])
        return PeerOpen(b, &b.peers[0], packet[:length], plain[:]) > 0
    }
    top: u64 = 100_000
    testing.expect(t, open_counter(a, b, top))
    testing.expect(t, open_counter(a, b, top - 300))
    testing.expect(t, !open_counter(a, b, top - 300))
    testing.expect(t, open_counter(a, b, top - (REPLAY_BITS - 1)))
    testing.expect(t, !open_counter(a, b, top - REPLAY_BITS))
    // moving on: what falls off is forgotten, what stays is remembered, and the places of the ones that left are free again
    testing.expect(t, open_counter(a, b, top + 1000))
    testing.expect(t, !open_counter(a, b, top - 300))
    testing.expect(t, !open_counter(a, b, top))
    testing.expect(t, open_counter(a, b, top + 1000 - 700))
    testing.expect(t, open_counter(a, b, top + 3 * REPLAY_BITS))
    testing.expect(t, open_counter(a, b, top + 3 * REPLAY_BITS - 300))
}

contains :: proc(haystack: []byte, needle: []byte) -> bool {
    for i in 0 ..= len(haystack) - len(needle) {
        if string(haystack[i:i + len(needle)]) == string(needle) {
            return true
        }
    }
    return false
}

@(test)
test_device_two_links_punch_and_chat_over_udp :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) {
        return
    }

    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("hello guest"), true, now))
    testing.expect(t, LinkSend(guest, 0, transmute([]byte)string("hello host"), true, now))
    TestPump(host, guest, &now, 10)
    buffer: [MAX_PAYLOAD]byte
    peer, length, ok := LinkReceive(guest, buffer[:])
    testing.expect(t, ok && peer == 0)
    testing.expect_value(t, string(buffer[:length]), "hello guest")
    _, length, ok = LinkReceive(host, buffer[:])
    testing.expect(t, ok)
    testing.expect_value(t, string(buffer[:length]), "hello host")
    _, _, ok = LinkReceive(host, buffer[:])
    testing.expect(t, !ok)

    connected: int
    for {
        event, has_event := LinkPollEvent(host)
        if !has_event {
            break
        }
        if event.kind == .PEER_CONNECTED {
            connected += 1
        }
    }
    testing.expect_value(t, connected, 1)

    // a graceful close is seen by the other side
    LinkDisconnect(guest, 0)
    TestPump(host, guest, &now, 5)
    testing.expect_value(t, LinkPeerCount(host), 0)
    lost: LinkEvent
    for {
        event, has_event := LinkPollEvent(host)
        if !has_event { break }
        if event.kind == .PEER_LOST { lost = event }
    }
    testing.expect_value(t, lost.kind, LinkEventKind.PEER_LOST)
    testing.expect(t, lost.goodbye, "a peer that closes says goodbye")
}

// A silence is lost too, but it is not a goodbye: the peer may be back
@(test)
LinkSilenceIsNotAGoodbyeTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) { return }
    for _ in 0 ..< SILENCE_MS / 100 + 5 {
        now += 100
        LinkUpdate(host, now)             // the guest says nothing any more
    }
    lost: LinkEvent
    for {
        event, has_event := LinkPollEvent(host)
        if !has_event { break }
        if event.kind == .PEER_LOST { lost = event }
    }
    testing.expect_value(t, lost.kind, LinkEventKind.PEER_LOST)
    testing.expect(t, !lost.goodbye, "a silence is not a goodbye")
}

@(test)
LinkReliableOverLossTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) {
        return
    }

    // a third of the datagrams that arrive are thrown away, on both sides (messages and acknowledgements)
    host.drop_percent = 33
    guest.drop_percent = 33

    TOTAL :: 100
    sent: int
    received: int
    buffer: [MAX_PAYLOAD]byte
    for _ in 0 ..< 3000 {
        if sent < TOTAL {
            message: [2]byte = {byte(sent), byte(sent >> 8)}
            if LinkSend(host, 0, message[:], true, now) {
                sent += 1
            }
        }
        TestPump(host, guest, &now, 1)
        for {
            _, length, ok := LinkReceive(guest, buffer[:])
            if !ok {
                break
            }
            // in order, exactly once
            testing.expect_value(t, length, 2)
            testing.expect_value(t, int(buffer[0]) | int(buffer[1]) << 8, received)
            received += 1
        }
        if received == TOTAL {
            break
        }
    }
    testing.expect_value(t, received, TOTAL)
    testing.expect(t, host.peers[0].resent > 0)
    testing.expect_value(t, host.peers[0].state, PeerState.CONNECTED)
}

@(test)
LinkLostMessageIsRepeatedTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) {
        return
    }
    buffer: [MAX_PAYLOAD]byte

    // the datagram of "one" is thrown away; "two" brings it along, so both arrive with no time for a resend
    guest.drop_percent = 100
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("one"), true, now))
    time.sleep(time.Millisecond)
    LinkUpdate(guest, now)
    guest.drop_percent = 0
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("two"), true, now))
    time.sleep(time.Millisecond)
    LinkUpdate(guest, now)
    for expected in ([]string{"one", "two"}) {
        _, length, ok := LinkReceive(guest, buffer[:])
        testing.expect(t, ok)
        testing.expect_value(t, string(buffer[:length]), expected)
    }
    testing.expect_value(t, host.peers[0].resent, u64(0))

    // without the copies the lost one is only found by the acknowledgement of a later one, and is resent before the later timers
    TestPump(host, guest, &now, 20)
    host.config.no_repeat = true
    guest.drop_percent = 100
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("three"), true, now))
    time.sleep(time.Millisecond)
    LinkUpdate(guest, now)
    guest.drop_percent = 0
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("four"), true, now))
    time.sleep(time.Millisecond)
    LinkUpdate(guest, now)
    _, _, early := LinkReceive(guest, buffer[:])
    testing.expect(t, !early)       // in order: "four" waits for "three"
    TestPump(host, guest, &now, 10)
    for expected in ([]string{"three", "four"}) {
        _, length, ok := LinkReceive(guest, buffer[:])
        testing.expect(t, ok)
        testing.expect_value(t, string(buffer[:length]), expected)
    }
    testing.expect(t, host.peers[0].resent >= 1)
}

@(test)
LinkLanesDoNotBlockEachOtherTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) {
        return
    }
    host.config.no_repeat = true
    buffer: [MAX_PAYLOAD]byte

    guest.drop_percent = 100
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("file 1"), true, now, 1))
    time.sleep(time.Millisecond)
    LinkUpdate(guest, now)
    guest.drop_percent = 0
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("file 2"), true, now, 1))
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("jump"), true, now, 0))
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("shoot"), true, now, 0))
    time.sleep(time.Millisecond)
    LinkUpdate(guest, now)
    // lane 0 is not held back by the loss on lane 1, lane 1 keeps its order
    for expected in ([]string{"jump", "shoot"}) {
        _, length, ok := LinkReceive(guest, buffer[:])
        testing.expect(t, ok)
        testing.expect_value(t, string(buffer[:length]), expected)
    }
    _, _, early := LinkReceive(guest, buffer[:])
    testing.expect(t, !early)
    TestPump(host, guest, &now, 30)
    for expected in ([]string{"file 1", "file 2"}) {
        _, length, ok := LinkReceive(guest, buffer[:])
        testing.expect(t, ok)
        testing.expect_value(t, string(buffer[:length]), expected)
    }
    _, _, extra := LinkReceive(guest, buffer[:])
    testing.expect(t, !extra)

    // bulk data cannot take the whole window: lane 0 still has room
    sent: int
    for LinkSend(host, 0, transmute([]byte)string("x"), true, now, 1) {
        sent += 1
    }
    testing.expect_value(t, sent, WINDOW - FIRST_LANE_SLOTS)
    testing.expect(t, LinkSend(host, 0, transmute([]byte)string("y"), true, now, 0))
}

@(test)
LinkPackAndBigMessageTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true, pack = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) {
        return
    }
    TestPump(host, guest, &now, 20)
    buffer: [MAX_PAYLOAD]byte
    // six messages, two datagrams: one for the reliable ones, one for the unreliable ones
    before: u64 = host.peers[0].tx_packets
    for text in ([]string{"a", "bb", "ccc"}) {
        testing.expect(t, LinkSend(host, 0, transmute([]byte)text, false, now))
        testing.expect(t, LinkSend(host, 0, transmute([]byte)text, true, now))
    }
    testing.expect_value(t, host.peers[0].tx_packets, before)
    LinkFlush(host, now)
    testing.expect_value(t, host.peers[0].tx_packets, before + 2)
    time.sleep(time.Millisecond)
    LinkUpdate(guest, now)
    for expected in ([]string{"a", "bb", "ccc", "a", "bb", "ccc"}) {
        _, length, ok := LinkReceive(guest, buffer[:])
        testing.expect(t, ok)
        testing.expect_value(t, string(buffer[:length]), expected)
    }

    // 100 000 bytes over a link that loses every tenth datagram, with game messages passing meanwhile
    sent := make([]byte, 100_000)
    defer delete(sent)
    into := make([]byte, 100_000)
    defer delete(into)
    for &value, i in sent {
        value = u8(i * 7 + i >> 8)
    }
    LinkBigReceiveInto(guest, 0, into)
    host.drop_percent, guest.drop_percent = 10, 10
    testing.expect(t, LinkBigSend(host, 0, sent))
    testing.expect(t, !LinkBigSend(host, 0, sent))
    received, done: bool
    messages: int
    for step in 0 ..< 2000 {
        if step < 20 {
            LinkSend(host, 0, transmute([]byte)string("tick"), true, now)
        }
        TestPump(host, guest, &now, 1)
        for {
            _, length, ok := LinkReceive(guest, buffer[:])
            if !ok {
                break
            }
            testing.expect_value(t, string(buffer[:length]), "tick")
            messages += 1
        }
        for {
            event, ok := LinkPollEvent(guest)
            if !ok {
                break
            }
            received |= event.kind == .BIG_RECEIVED
        }
        for {
            event, ok := LinkPollEvent(host)
            if !ok {
                break
            }
            done |= event.kind == .BIG_SENT
        }
        if received && done && messages == 20 {
            break
        }
    }
    testing.expect(t, received)
    testing.expect(t, done)
    testing.expect_value(t, messages, 20)
    testing.expect(t, slice.equal(LinkBigReceived(guest, 0), sent))
}

@(test)
LinkPunchFailsWithoutAnswerTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    LinkGatherBegin(host, nil, now)
    LinkGatherBegin(guest, nil, now)
    LinkHost(host, "Host")
    // the host never receives the reply, so nobody answers the punches of the guest
    LinkJoin(guest, LinkMakeInvite(host), "Guest", now)
    TestPump(host, guest, &now, PUNCH_TIMEOUT_MS / 10 + 5)
    testing.expect_value(t, guest.peers[0].state, PeerState.FAILED)
    found: bool
    for {
        event, has_event := LinkPollEvent(guest)
        if !has_event {
            break
        }
        found ||= event.kind == .PEER_FAILED
    }
    testing.expect(t, found)

    // the reply code arrives late: the guest starts again, the host accepts, and they connect
    testing.expect(t, !LinkPeerRetry(host, 0, now), "only a failed peer is retried")
    testing.expect(t, LinkPeerRetry(guest, 0, now))
    testing.expect_value(t, guest.peers[0].state, PeerState.PUNCHING)
    reply_text: [CODE_TEXT_MAX]byte
    reply_code, reply_ok := InviteEncode(LinkMakeInvite(guest), reply_text[:])
    reply, decoded := InviteDecode(reply_code)
    testing.expect(t, reply_ok && decoded)
    _, accepted := LinkAcceptReply(host, reply, now)
    testing.expect(t, accepted)
    TestPump(host, guest, &now, 100)
    testing.expect_value(t, guest.peers[0].state, PeerState.CONNECTED)
    testing.expect_value(t, LinkPeerCount(host), 1)
}

@(test)
test_device_the_lan_address_is_found :: proc(t: ^testing.T) {
    testing.expect(t, IsLanAddress(net.IP4_Address{192, 168, 1, 5}))
    testing.expect(t, IsLanAddress(net.IP4_Address{10, 0, 0, 1}))
    testing.expect(t, IsLanAddress(net.IP4_Address{172, 20, 0, 1}))
    testing.expect(t, IsLanAddress(net.IP4_Address{169, 254, 1, 1}))
    testing.expect(t, IsLanAddress(net.IP4_Address{127, 0, 0, 1}))
    testing.expect(t, !IsLanAddress(net.IP4_Address{172, 32, 0, 1}))
    testing.expect(t, !IsLanAddress(net.IP4_Address{100, 100, 1, 1}))      // carrier grade NAT / Tailscale: not known to be a neighbour
    testing.expect(t, !IsLanAddress(net.IP4_Address{8, 8, 8, 8}))
    testing.expect(t, IsLanAddress(net.IP6_Address{0xfd00, 0, 0, 0, 0, 0, 0, 1}))
    testing.expect(t, IsLanAddress(net.IP6_Address{0xfe80, 0, 0, 0, 0, 0, 0, 1}))
    testing.expect(t, !IsLanAddress(net.IP6_Address{0x2001, 0xdb8, 0, 0, 0, 0, 0, 1}))

    link: ^Link = new(Link)
    defer free(link)
    testing.expect_value(t, LinkPeerPath(link, 0), PeerPath.NONE)
    link.peers[0].state = .CONNECTED
    link.peers[0].endpoint = {address = net.IP4_Address{192, 168, 0, 7}, port = 1}
    testing.expect_value(t, LinkPeerPath(link, 0), PeerPath.LAN)
    link.peers[0].endpoint.address = net.IP4_Address{203, 0, 113, 9}
    testing.expect_value(t, LinkPeerPath(link, 0), PeerPath.DIRECT)
    link.peers[0].via_relay = true
    testing.expect_value(t, LinkPeerPath(link, 0), PeerPath.RELAY)
}

@(test)
LinkStatsMeasureLossBothWaysTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    testing.expect(t, TestConnect(t, host, guest, &now))
    LinkProbeSet(guest, PROBE_DEFAULT_MS)
    LinkProbeSet(host, PROBE_DEFAULT_MS)
    // clean link first: nothing lost, a round trip that exists
    TestPump(host, guest, &now, 600)
    clean: PeerStats = LinkPeerStats(guest, 0, now)
    testing.expect(t, clean.rtt_ms >= 0, "a round trip was measured")
    testing.expect(t, clean.loss_round >= 0 && clean.loss_round < 0.05, "no loss on a clean link")
    testing.expect(t, clean.loss_out < 0.05 && clean.loss_in < 0.05)
    // the host throws away 30 percent of what it receives: the guest's packets are lost on the way out
    host.drop_percent = 30
    TestPump(host, guest, &now, 700)
    guest_view: PeerStats = LinkPeerStats(guest, 0, now)
    host_view: PeerStats = LinkPeerStats(host, 0, now)
    testing.expectf(t, guest_view.loss_out > 0.15 && guest_view.loss_out < 0.45, "the guest sees its own packets lost, got %v", guest_view.loss_out)
    testing.expectf(t, host_view.loss_in > 0.15 && host_view.loss_in < 0.45, "the host sees the guest's packets missing, got %v", host_view.loss_in)
    testing.expectf(t, guest_view.loss_round > 0.15 && guest_view.loss_round < 0.5, "probes come back less often, got %v", guest_view.loss_round)
    testing.expect(t, guest_view.loss_in < 0.05, "what the host sends arrives")
}

// Far more than 64 small messages can be on the way, and one far ahead is acknowledged by itself while an older one is missing
@(test)
LinkWideWindowTest :: proc(t: ^testing.T) {
    sender: ^Link = new(Link)
    receiver: ^Link = new(Link)
    defer { free(sender); free(receiver) }
    from: ^Peer = &sender.peers[0]
    to: ^Peer = &receiver.peers[0]
    from.flight_limit = FLIGHT_MAX
    count: int
    for count < 1000 && PeerQueueReliableForTest(sender, from, count) {
        count += 1
    }
    testing.expect_value(t, count, WINDOW)
    testing.expect(t, WINDOW >= 256)

    // message 0 is lost, 200 arrived
    to.recv_have[200] = true
    ack: [ACK_MAX]byte
    length: int = PutAck(ack[:], to)
    testing.expect_value(t, length, 3 + 25)         // as many mask bytes as it takes, no more
    next, mask, size, ok := GetAck(ack[:length])
    testing.expect(t, ok && next == 0 && size == length)
    LinkHandleAck(from, next, mask, 1000)
    testing.expect(t, from.send_acked[200])
    testing.expect(t, !from.send_acked[199] && !from.send_acked[0])
    testing.expect_value(t, from.send_count, WINDOW)

    // nothing missing: the acknowledgement is three bytes
    to.recv_have[200] = false
    testing.expect_value(t, PutAck(ack[:], to), 3)
    // a mask that says it is longer than the packet is refused
    short: [4]byte = {0, 0, 9, 1}
    _, _, _, accepted := GetAck(short[:])
    testing.expect(t, !accepted)
}

@(private = "file")
PeerQueueReliableForTest :: proc(link: ^Link, peer: ^Peer, value: int) -> bool {
    link.config.pack = true             // queued only, nothing is sent: there is no socket
    word: [2]byte = {u8(value), u8(value >> 8)}
    return PeerQueueReliable(link, peer, nil, word[:], 0, 0, 0)
}

// The limit of unacknowledged bytes grows only on a new round trip: after a burst of losses every acknowledgement is for a resent message, and
// the old (healthy) round trip must not let the sender pile onto a line that is already full
@(test)
LinkFlightNeedsFreshRoundTripTest :: proc(t: ^testing.T) {
    peer: ^Peer = new(Peer)
    defer free(peer)
    peer.flight_limit, peer.rtt_ms, peer.rtt_best_ms = FLIGHT_START, 100, 100
    // acknowledgement of a resent message
    peer.send_count, peer.send_attempts[0], peer.flight_full = 1, 1, true
    LinkHandleAck(peer, 1, nil, 1000)
    testing.expect_value(t, peer.flight_limit, FLIGHT_START)
    // of one sent once: it says how long the round trip is now
    peer.send_count, peer.send_attempts[1], peer.send_last_ms[1], peer.flight_full = 1, 0, 1900, true
    LinkHandleAck(peer, 2, nil, 2000)
    testing.expect_value(t, peer.flight_limit, FLIGHT_START + FLIGHT_START / 4)
}

// A timer that ran out may mean the round trip grew: the timer stays longer until a message sent once is acknowledged (else every message is
// resent before its acknowledgement and none can ever be measured)
@(test)
LinkResendBacksOffTest :: proc(t: ^testing.T) {
    peer: ^Peer = new(Peer)
    defer free(peer)
    peer.rtt_ms, peer.rtt_var_ms, peer.rtt_best_ms = 100, 0, 100
    usual: i64 = PeerResendMs(peer, 0)
    PeerTimedOut(peer, 1000)
    PeerTimedOut(peer, 1001)        // the rest of the same burst
    testing.expect_value(t, PeerResendMs(peer, 0), 2 * usual)
    PeerTimedOut(peer, 2000)
    testing.expect_value(t, PeerResendMs(peer, 0), 4 * usual)
    peer.send_count, peer.send_last_ms[0] = 1, 2900
    LinkHandleAck(peer, 1, nil, 3000)
    testing.expect(t, PeerResendMs(peer, 0) <= usual * 2 && peer.resend_backoff == 0)
}

// 400 reliable messages, one every 10 ms, over a line that loses 10 percent each way: delivered in order and once, and how much the sender had to resend
@(private = "file")
RepairRun :: proc(t: ^testing.T, repairs: bool, limit: int = 0, corrupt: int = 0, drop: int = 10) -> (resent: u64, repairs_sent: u64, repairs_used: u64, delivered: int, corrupted: u64) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true, repairs = repairs, repair_limit = limit}))
    testing.expect(t, LinkInit(guest, {loopback_only = true, repairs = repairs}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) { return }
    host.drop_percent, guest.drop_percent = drop, drop
    host.corrupt_percent, guest.corrupt_percent = corrupt, corrupt
    TOTAL :: 400
    sent: int
    buffer: [MAX_PAYLOAD]byte
    for _ in 0 ..< 3000 {
        if sent < TOTAL {
            message: [200]byte
            message[0], message[1] = byte(sent), byte(sent >> 8)
            for i in 2 ..< len(message) { message[i] = byte(sent * 7 + i) }
            if LinkSend(host, 0, message[:], true, now) { sent += 1 }
        }
        TestPump(host, guest, &now, 1)
        for {
            _, length, ok := LinkReceive(guest, buffer[:])
            if !ok { break }
            testing.expect_value(t, length, 200)
            testing.expect_value(t, int(buffer[0]) | int(buffer[1]) << 8, delivered)
            testing.expect_value(t, buffer[100], byte(delivered * 7 + 100))
            delivered += 1
        }
        if delivered == TOTAL { break }
    }
    return host.peers[0].resent, host.peers[0].repairs_sent, guest.peers[0].repairs_used, delivered, host.corrupted + guest.corrupted
}

@(test)
LinkRepairsRecoverLostMessagesTest :: proc(t: ^testing.T) {
    if !REPAIRS {
        fmt.println("SKIPPED: built without repairs (P2P_REPAIRS=false)")
        return
    }
    plain_resent, plain_sent, _, plain_delivered, _ := RepairRun(t, false)
    resent, sent, used, delivered, _ := RepairRun(t, true)
    testing.expect_value(t, plain_delivered, 400)
    testing.expect_value(t, delivered, 400)
    testing.expect_value(t, plain_sent, u64(0))
    testing.expect(t, sent > 0, "repairs went out")
    testing.expect(t, used > 0, "a message came back through a repair")
    testing.expectf(t, resent < plain_resent, "fewer resends with repairs: %d against %d", resent, plain_resent)
}

// The limit of the whole Link: 2 kB/s over about 4 s of play is under 10 kB of repairs (the bucket starts at half a second of it), and the messages still all arrive
@(test)
LinkRepairLimitHoldsTest :: proc(t: ^testing.T) {
    if !REPAIRS {
        fmt.println("SKIPPED: built without repairs (P2P_REPAIRS=false)")
        return
    }
    _, free_sent, _, _, _ := RepairRun(t, true)
    _, limited_sent, _, delivered, _ := RepairRun(t, true, 2000)
    testing.expect_value(t, delivered, 400)
    testing.expectf(t, limited_sent > 0 && limited_sent * 3 < free_sent, "the limit holds repairs back: %d against %d", limited_sent, free_sent)
}

// Damaged packets (a flipped byte, a flipped header bit, a cut, a copy delivered twice) are refused by the seal and the replay window: every message still comes once, in order,
// with its own bytes (RepairRun checks that for each one), with and without repairs, on a line that also loses packets, and a damaged repair packet does not poison the decoder.
@(test)
LinkDamagedPacketsNeverBecomeMessagesTest :: proc(t: ^testing.T) {
    for repairs in ([?]bool{false, true}) {
        if repairs && !REPAIRS { continue }
        for case_ in ([?][2]int{{0, 15}, {10, 10}, {20, 25}}) {
            _, _, _, delivered, corrupted := RepairRun(t, repairs, 0, case_[1], case_[0])
            testing.expectf(t, delivered == 400, "repairs %v, loss %d%%, damage %d%%: %d of 400 arrived", repairs, case_[0], case_[1], delivered)
            testing.expectf(t, corrupted > 50, "the line damaged packets (%d)", corrupted)
        }
    }
}

// The connecting itself over a line that damages packets (the punches and answers are resent)
@(test)
LinkConnectsOverADamagingLineTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    host.corrupt_percent, guest.corrupt_percent = 30, 30
    now: i64
    LinkGatherBegin(host, nil, now)
    LinkGatherBegin(guest, nil, now)
    TestPump(host, guest, &now, 2)
    LinkHost(host, "Host")
    text: [CODE_TEXT_MAX]byte
    invite_text, ok := InviteEncode(LinkMakeInvite(host), text[:])
    testing.expect(t, ok)
    invite, invite_ok := InviteDecode(invite_text)
    testing.expect(t, invite_ok)
    testing.expect(t, LinkJoin(guest, invite, "Guest", now))
    reply_text: [CODE_TEXT_MAX]byte
    reply_code, reply_ok := InviteEncode(LinkMakeInvite(guest), reply_text[:])
    testing.expect(t, reply_ok)
    reply, reply_decoded := InviteDecode(reply_code)
    testing.expect(t, reply_decoded)
    _, accepted := LinkAcceptReply(host, reply, now)
    testing.expect(t, accepted)
    TestPump(host, guest, &now, 400)
    testing.expect_value(t, LinkPeerCount(host), 1)
    testing.expect_value(t, LinkPeerCount(guest), 1)
    testing.expect(t, host.corrupted + guest.corrupted > 0)
}

// A peer that does not switch repairs on is never sent any, and still gets everything
@(test)
LinkRepairsNeedBothEndsTest :: proc(t: ^testing.T) {
    host := new(Link)
    defer free(host)
    guest := new(Link)
    defer free(guest)
    testing.expect(t, LinkInit(host, {loopback_only = true, repairs = true}))
    testing.expect(t, LinkInit(guest, {loopback_only = true}))
    defer LinkClose(host)
    defer LinkClose(guest)
    now: i64
    if !TestConnect(t, host, guest, &now) { return }
    host.drop_percent = 10
    guest.drop_percent = 10
    for i in 0 ..< 200 {
        message: [4]byte = {byte(i), 0, 0, 0}
        LinkSend(host, 0, message[:], true, now)
        TestPump(host, guest, &now, 1)
    }
    TestPump(host, guest, &now, 300)
    testing.expect(t, !host.peers[0].repair_ok && !guest.peers[0].repair_ok)
    testing.expect_value(t, host.peers[0].repairs_sent, u64(0))
}
