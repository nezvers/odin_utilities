package p2p

// A direct channel beside the relay, for peers that cannot send UDP: two web pages (a WebRTC data channel, rtc_web.odin). They meet
// through the relay as always; then they swap the channel's descriptions (offer, answer) as sealed packets over it, and the open
// channel is one more direct path: a punch through it is answered through it, and the connection moves there like to a UDP path.
// A channel that closes or goes quiet gives the connection back to the relay. The channel itself sits behind the procs of RtcDriver,
// so all of this runs in the desktop tests with a fake one.
//
// A desktop program's channel (rtc_native.odin) only answers. The side with the lower id offers; when that is a side that cannot, it
// ASKs the other to. Two desktop programs ask each other in vain, and have no use for it: they have UDP.

import "core:net"

RTC_SDP_MAX :: 4096                 // one description with its candidates
RTC_HEADER :: 6                     // type u8, generation u8, piece u8, pieces u8, whole length u16
RTC_PIECE :: MAX_PAYLOAD - RTC_HEADER
RTC_SIGNAL_MS :: 1000               // the description is sent again this often until the other side has acted on it
RTC_TIMEOUT_MS :: 15000             // an attempt that has no open channel by then is given up
RTC_RETRY_MS :: 10000
RTC_ATTEMPTS :: 3                   // in a row without success; an open channel starts the count again
RTC_ASKS :: 5                       // how often a side that only answers asks for an offer
RTC_ACCEPT_MS :: 5000               // an answering side takes a new attempt of a peer this long after the last one at the soonest
RTC_SILENCE_MS :: 3000              // the keepalive comes every second: this quiet, the channel is not carrying

RtcState :: enum {
    CONNECTING,
    OPEN,
    CLOSED,                         // failed or ended, for good
}

// The channel underneath. A `handle` is one connection attempt; 0 is none.
RtcDriver :: struct {
    user: rawptr,
    answers_only: bool,                                             // it cannot make an offer
    update: proc(user: rawptr, handle: i32),                        // optional: every LinkUpdate
    open: proc(user: rawptr, offer: []byte) -> i32,                 // an empty offer: make one; else answer it. 0: cannot
    local: proc(user: rawptr, handle: i32, buffer: []byte) -> int,  // our description once it is complete, 0: not yet
    answer: proc(user: rawptr, handle: i32, description: []byte),   // the answer to our offer
    state: proc(user: rawptr, handle: i32) -> RtcState,
    send: proc(user: rawptr, handle: i32, data: []byte),            // unordered, never resent, dropped when it cannot go
    receive: proc(user: rawptr, handle: i32, buffer: []byte) -> int,
    close: proc(user: rawptr, handle: i32),
}

@(private)
RtcSignal :: enum u8 {
    OFFER = 1,
    ANSWER,
    ASK,                            // "make me an offer" (the one byte it carries means nothing)
}

RtcPeer :: struct {
    handle: i32,
    peer_id: u32,                   // whose this is: the slot may have got another peer
    generation: u8,                 // of the attempt, chosen by the side that offers
    attempts: int,
    started_ms: i64,
    sent_ms: i64,
    ended_ms: i64,
    accepted_ms: i64,               // when we last answered an offer of this peer, 0: never
    rx_ms: i64,                     // last datagram through the channel
    local: [RTC_SDP_MAX]byte,
    local_length: int,
    remote: [RTC_SDP_MAX]byte,
    remote_length: int,
    remote_pieces: u8,              // bit per piece that has arrived
    remote_count: u8,
    answered: bool,                 // the side that offers has handed the answer to its driver
    asked: bool,                    // the other side cannot offer and asked us to
    asks: int,
}

Rtc :: struct {
    driver: RtcDriver,
    peers: [MAX_PEERS]RtcPeer,
    native: [MAX_PEERS]rawptr,      // the connections of a desktop program (rtc_native.odin), by handle
}

// Gives a link a way to open direct channels. LinkInit of a page does it (LinkConfig.no_webrtc keeps it from doing so).
LinkRtcDriver :: proc(link: ^Link, driver: RtcDriver) {
    link.rtc.driver = driver
}

// A made up address that stands for "through the channel of the peer in `slot`", as DerpEndpoint does for the relay.
@(private)
RtcEndpoint :: proc(slot: int) -> net.Endpoint {
    return {address = net.IP6_Address{0xfd0d, 0x0e30, 0, 0, 0, 0, 0, u16be(slot + 1)}, port = 1}
}

@(private)
RtcEndpointSlot :: proc(endpoint: net.Endpoint) -> (slot: int, ok: bool) {
    for i in 0 ..< MAX_PEERS {
        if endpoint == RtcEndpoint(i) {
            return i, true
        }
    }
    return
}

@(private)
LinkRtcSend :: proc(link: ^Link, slot: int, data: []byte) {
    rtc: ^RtcPeer = &link.rtc.peers[slot]
    if rtc.handle != 0 {
        link.rtc.driver.send(link.rtc.driver.user, rtc.handle, data)
    }
}

// Ends the attempt (or channel) of a slot. What counts the attempts stays.
@(private)
RtcEnd :: proc(link: ^Link, slot: int, now_ms: i64) {
    rtc: ^RtcPeer = &link.rtc.peers[slot]
    if rtc.handle != 0 {
        link.rtc.driver.close(link.rtc.driver.user, rtc.handle)
        rtc.handle = 0
        rtc.ended_ms = now_ms
    }
    rtc.local_length, rtc.remote_length, rtc.remote_pieces, rtc.remote_count, rtc.answered = 0, 0, 0, 0, false
}

// Back to the relay, when the connection is on the channel of this slot.
@(private)
RtcFallBack :: proc(link: ^Link, slot: int) {
    peer: ^Peer = &link.peers[slot]
    if peer.state != .CONNECTED || peer.via_relay || peer.endpoint != RtcEndpoint(slot) || !peer.has_derp {
        return
    }
    peer.endpoint = DerpEndpoint(slot)
    peer.via_relay = true
    peer.rtt_best_ms = 0            // another path: what was fast before says nothing about it
}

@(private)
LinkRtcClose :: proc(link: ^Link) {
    if link.rtc.driver.open == nil {
        return
    }
    for slot in 0 ..< MAX_PEERS {
        RtcEnd(link, slot, 0)
    }
}

@(private)
RtcSendDescription :: proc(link: ^Link, slot: int, kind: RtcSignal) {
    peer: ^Peer = &link.peers[slot]
    rtc: ^RtcPeer = &link.rtc.peers[slot]
    pieces: int = (rtc.local_length + RTC_PIECE - 1) / RTC_PIECE
    body: [MAX_PAYLOAD]byte
    for piece in 0 ..< pieces {
        at: int = piece * RTC_PIECE
        length: int = min(rtc.local_length - at, RTC_PIECE)
        body[0], body[1], body[2], body[3] = u8(kind), rtc.generation, u8(piece), u8(pieces)
        PutU16BE(body[4:], u16(rtc.local_length))
        copy(body[RTC_HEADER:], rtc.local[at:at + length])
        // always through the relay: it is the path that is known to work
        LinkSendPacket(link, peer, DerpEndpoint(slot), .RTC, body[:RTC_HEADER + length], nil, true)
    }
}

// Does this side make the offer for the peer?
@(private)
RtcOffers :: proc(link: ^Link, slot: int) -> bool {
    peer: ^Peer = &link.peers[slot]
    rtc: ^RtcPeer = &link.rtc.peers[slot]
    return !link.rtc.driver.answers_only && (link.id < peer.id || rtc.asked && rtc.peer_id == peer.id)
}

// A piece of the other side's description.
@(private)
LinkRtcSignal :: proc(link: ^Link, slot: int, body: []byte, now_ms: i64) {
    driver: ^RtcDriver = &link.rtc.driver
    if driver.open == nil || len(body) <= RTC_HEADER {
        return
    }
    peer: ^Peer = &link.peers[slot]
    rtc: ^RtcPeer = &link.rtc.peers[slot]
    kind: RtcSignal = RtcSignal(body[0])
    generation, piece, pieces := body[1], int(body[2]), int(body[3])
    length: int = int(GetU16BE(body[4:]))
    if kind == .ASK {
        // from a side that only answers; the higher id of the two would not have offered by itself
        if !driver.answers_only && link.id > peer.id && (rtc.peer_id != peer.id || !rtc.asked) {
            rtc.peer_id, rtc.asked = peer.id, true
        }
        return
    }
    offers: bool = RtcOffers(link, slot)
    if length > RTC_SDP_MAX || pieces == 0 || pieces != (length + RTC_PIECE - 1) / RTC_PIECE || piece >= pieces ||
       len(body) - RTC_HEADER != min(length - piece * RTC_PIECE, RTC_PIECE) {
        return
    }
    if offers {
        if kind != .ANSWER || rtc.handle == 0 || generation != rtc.generation || rtc.answered {
            return
        }
    } else {
        if kind != .OFFER {
            return
        }
        // each attempt makes keys and sends packets where the offer says, also one made from the same offer as the last: the offer is
        // repeated, so a real one only waits
        if rtc.peer_id == peer.id && rtc.accepted_ms != 0 && now_ms - rtc.accepted_ms < RTC_ACCEPT_MS {
            return
        }
        if rtc.peer_id != peer.id || generation != rtc.generation {
            // a new attempt of the other side: ours for an older one is worth nothing now
            RtcFallBack(link, slot)
            RtcEnd(link, slot, now_ms)
            rtc.peer_id, rtc.generation = peer.id, generation
        } else if rtc.handle != 0 || rtc.remote_count != 0 && rtc.remote_pieces == (1 << rtc.remote_count) - 1 {
            return                  // already answering it (or it was tried and failed)
        }
    }
    if int(rtc.remote_count) != pieces || rtc.remote_length != length {
        rtc.remote_count, rtc.remote_length, rtc.remote_pieces = u8(pieces), length, 0
    }
    copy(rtc.remote[piece * RTC_PIECE:], body[RTC_HEADER:])
    rtc.remote_pieces |= 1 << u8(piece)
    if rtc.remote_pieces != (1 << rtc.remote_count) - 1 {
        return
    }
    if offers {
        driver.answer(driver.user, rtc.handle, rtc.remote[:rtc.remote_length])
        rtc.answered = true
    } else {
        rtc.handle = driver.open(driver.user, rtc.remote[:rtc.remote_length])
        rtc.started_ms, rtc.sent_ms, rtc.rx_ms = now_ms, now_ms - RTC_SIGNAL_MS, now_ms
        rtc.accepted_ms = max(now_ms, 1)
    }
}

@(private)
LinkRtcUpdate :: proc(link: ^Link, now_ms: i64) {
    driver: ^RtcDriver = &link.rtc.driver
    if driver.open == nil {
        return
    }
    buffer: [PACKET_HEADER + PACKET_CRYPTO + PACKET_EXTRA + MAX_PAYLOAD + 64]byte
    for slot in 0 ..< MAX_PEERS {
        peer: ^Peer = &link.peers[slot]
        rtc: ^RtcPeer = &link.rtc.peers[slot]
        if peer.state != .CONNECTED || rtc.peer_id != peer.id {
            // gone, or the slot has another peer now
            if rtc.handle != 0 || rtc.peer_id != 0 {
                RtcEnd(link, slot, now_ms)
                rtc.peer_id, rtc.attempts, rtc.generation, rtc.ended_ms, rtc.accepted_ms = 0, 0, 0, 0, 0
                rtc.asked, rtc.asks = false, 0
            }
            if peer.state != .CONNECTED {
                continue
            }
        }
        offers: bool = RtcOffers(link, slot)
        if rtc.handle == 0 {
            if driver.answers_only && link.id < peer.id && peer.via_relay && peer.has_derp && link.derp.state == .READY && rtc.asks < RTC_ASKS &&
               (rtc.asks == 0 || now_ms - rtc.sent_ms >= RTC_SIGNAL_MS) {
                rtc.peer_id = peer.id
                rtc.sent_ms = now_ms
                rtc.asks += 1
                ask: [RTC_HEADER + 1]byte = {u8(RtcSignal.ASK), 0, 0, 1, 0, 1, 0}
                LinkSendPacket(link, peer, DerpEndpoint(slot), .RTC, ask[:], nil, true)
            }
            if offers && peer.via_relay && peer.has_derp && link.derp.state == .READY && rtc.attempts < RTC_ATTEMPTS &&
               (rtc.ended_ms == 0 || now_ms - rtc.ended_ms >= RTC_RETRY_MS) {
                rtc.peer_id = peer.id
                rtc.generation += 1
                rtc.attempts += 1
                rtc.handle = driver.open(driver.user, nil)
                rtc.started_ms, rtc.sent_ms, rtc.rx_ms = now_ms, now_ms - RTC_SIGNAL_MS, now_ms
            }
            continue
        }

        if driver.update != nil {
            driver.update(driver.user, rtc.handle)
        }
        handle: i32 = rtc.handle
        for _ in 0 ..< DATAGRAMS_PER_UPDATE {
            if rtc.handle != handle {
                break               // what was read ended this attempt
            }
            length: int = driver.receive(driver.user, handle, buffer[:])
            if length <= 0 {
                break
            }
            rtc.rx_ms = now_ms
            if !LinkDropped(link) {
                LinkHandleDatagram(link, RtcEndpoint(slot), buffer[:length], now_ms)
            }
            if peer.state != .CONNECTED {
                break
            }
        }
        if peer.state != .CONNECTED || rtc.handle != handle {
            continue
        }

        switch driver.state(driver.user, rtc.handle) {
        case .CLOSED:
            RtcFallBack(link, slot)
            RtcEnd(link, slot, now_ms)
        case .OPEN:
            rtc.attempts = 0
            if peer.via_relay {
                // the same upgrade as for a UDP path: an answered punch moves the connection
                if now_ms - rtc.sent_ms >= RTC_SIGNAL_MS {
                    rtc.sent_ms = now_ms
                    LinkSendPacket(link, peer, RtcEndpoint(slot), .PUNCH, nil)
                }
            } else if now_ms - rtc.rx_ms >= RTC_SILENCE_MS {
                RtcFallBack(link, slot)
            }
        case .CONNECTING:
            if now_ms - rtc.started_ms >= RTC_TIMEOUT_MS {
                RtcEnd(link, slot, now_ms)
                continue
            }
            if rtc.local_length == 0 {
                rtc.local_length = driver.local(driver.user, rtc.handle, rtc.local[:])
            }
            if rtc.local_length > 0 && !rtc.answered && now_ms - rtc.sent_ms >= RTC_SIGNAL_MS {
                rtc.sent_ms = now_ms
                RtcSendDescription(link, slot, .OFFER if offers else .ANSWER)
            }
        }
    }
}
