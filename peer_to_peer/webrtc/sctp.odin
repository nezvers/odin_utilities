#+build !js
package webrtc

// SCTP over DTLS (RFC 9260, 8261) for one data channel that is unordered and never resends (RFC 8831 with maxRetransmits 0):
// every message of ours is one DATA chunk, a lost one is given up with FORWARD TSN (RFC 3758) so the other side stops waiting.
// What the page sends may come in pieces (it fills its packets), those are put together here.

import "core:crypto"
import "core:net"
import "core:testing"

SCTP_PORT :: 5000
SCTP_HEADER :: 12
SCTP_WINDOW :: 1024             // how far ahead of the oldest missing chunk we keep track
SCTP_FRAGMENTS :: 24
SCTP_ABANDON_MS :: 200          // a chunk unacknowledged this long is given up (nothing is sent again, so only the order of news matters)
SCTP_RESEND_MS :: 500
SCTP_STREAM :: 0
PPID_BINARY :: 53

CHUNK_DATA :: 0
CHUNK_INIT :: 1
CHUNK_INIT_ACK :: 2
CHUNK_SACK :: 3
CHUNK_HEARTBEAT :: 4
CHUNK_HEARTBEAT_ACK :: 5
CHUNK_ABORT :: 6
CHUNK_SHUTDOWN :: 7
CHUNK_SHUTDOWN_ACK :: 8
CHUNK_COOKIE_ECHO :: 10
CHUNK_COOKIE_ACK :: 11
CHUNK_RECONFIG :: 130
CHUNK_FORWARD_TSN :: 192

DATA_END :: 1
DATA_BEGIN :: 2
DATA_UNORDERED :: 4

SctpPhase :: enum {
    CLOSED,
    COOKIE_WAIT,                // our INIT is out
    COOKIE_ECHOED,
    ESTABLISHED,
}

SctpFragment :: struct {
    used: bool,
    tsn: u32,
    flags: u8,
    length: int,
    data: [MESSAGE_MAX]byte,
}

Sctp :: struct {
    phase: SctpPhase,
    tag: u32,                   // what the other side puts into its packets to us
    peer_tag: u32,
    next_tsn: u32,              // of our next DATA
    acked: u32,                 // the other side has everything up to this one
    sent_ms: [SCTP_WINDOW]i64,
    forward_ms: i64,
    received: u32,              // we have everything up to this one
    ahead: [SCTP_WINDOW]bool,   // by tsn % SCTP_WINDOW, beyond `received`
    sack_due: bool,
    cookie: [512]byte,
    cookie_length: int,
    timer_ms: i64,
    fragments: [SCTP_FRAGMENTS]SctpFragment,
}

@(private)
SctpInit :: proc(sctp: ^Sctp) {
    random: [8]byte
    crypto.rand_bytes(random[:])
    sctp.tag = get_u32(random[:]) | 1       // never 0
    sctp.next_tsn = get_u32(random[4:])
    sctp.acked = sctp.next_tsn - 1
}

// is `a` after `b` on the circle of 32 bit numbers?
@(private)
tsn_after :: proc(a, b: u32) -> bool {
    return i32(a - b) > 0
}

crc32c :: proc(data: []byte) -> u32 {
    value: u32 = 0xFFFFFFFF
    for octet in data {
        value ~= u32(octet)
        for _ in 0 ..< 8 {
            value = value >> 1 ~ (0x82F63B78 & -(value & 1))
        }
    }
    return ~value
}

// Header, one chunk (value in two parts, padded), checksum, out through DTLS
@(private)
SctpSendChunk :: proc(rtc: ^WebRtc, tag: u32, kind, flags: u8, value: []byte, more: []byte = nil) {
    buffer: [SCTP_HEADER + 4 + MESSAGE_MAX + 64]byte
    length: int = 4 + len(value) + len(more)
    if SCTP_HEADER + length + 3 > len(buffer) {
        return
    }
    put_u16(buffer[0:], SCTP_PORT)
    put_u16(buffer[2:], SCTP_PORT)
    put_u32(buffer[4:], tag)
    buffer[SCTP_HEADER], buffer[SCTP_HEADER + 1] = kind, flags
    put_u16(buffer[SCTP_HEADER + 2:], u16(length))
    copy(buffer[SCTP_HEADER + 4:], value)
    copy(buffer[SCTP_HEADER + 4 + len(value):], more)
    total: int = SCTP_HEADER + (length + 3) & ~int(3)
    checksum: u32 = crc32c(buffer[:total])
    // the one number of SCTP that travels least significant byte first
    buffer[8], buffer[9], buffer[10], buffer[11] = byte(checksum), byte(checksum >> 8), byte(checksum >> 16), byte(checksum >> 24)
    DtlsSendData(rtc, buffer[:total])
}

// The body of INIT and of INIT ACK: our tag, window, streams, first TSN, and that we know FORWARD TSN
@(private)
SctpInitBody :: proc(sctp: ^Sctp, out: []byte) -> int {
    put_u32(out[0:], sctp.tag)
    put_u32(out[4:], 1 << 20)
    put_u16(out[8:], 16)
    put_u16(out[10:], 16)
    put_u32(out[12:], sctp.acked + 1)
    // Forward-TSN-Supported, and Supported Extensions naming the FORWARD TSN chunk
    PARAMETERS := [?]byte{0xC0, 0x00, 0x00, 0x04, 0x80, 0x08, 0x00, 0x05, CHUNK_FORWARD_TSN, 0, 0, 0}
    return 16 + copy(out[16:], PARAMETERS[:])
}

@(private)
SctpSendInit :: proc(rtc: ^WebRtc) {
    body: [32]byte
    length: int = SctpInitBody(&rtc.sctp, body[:])
    rtc.sctp.timer_ms = rtc.now_ms
    SctpSendChunk(rtc, 0, CHUNK_INIT, 0, body[:length])
}

@(private)
SctpUpdate :: proc(rtc: ^WebRtc) {
    sctp: ^Sctp = &rtc.sctp
    if rtc.dtls.phase != .CONNECTED || rtc.state == .CLOSED {
        return
    }
    switch sctp.phase {
    case .CLOSED:
        // either side may start; starting at once saves a round trip, and two starts at the same time are settled by the protocol
        sctp.phase = .COOKIE_WAIT
        SctpSendInit(rtc)
    case .COOKIE_WAIT:
        if rtc.now_ms - sctp.timer_ms >= SCTP_RESEND_MS {
            SctpSendInit(rtc)
        }
    case .COOKIE_ECHOED:
        if rtc.now_ms - sctp.timer_ms >= SCTP_RESEND_MS {
            sctp.timer_ms = rtc.now_ms
            SctpSendChunk(rtc, sctp.peer_tag, CHUNK_COOKIE_ECHO, 0, sctp.cookie[:sctp.cookie_length])
        }
    case .ESTABLISHED:
        SctpForward(rtc)
    }
}

// Gives up what has not been acknowledged for a while
@(private)
SctpForward :: proc(rtc: ^WebRtc) {
    sctp: ^Sctp = &rtc.sctp
    point: u32 = sctp.acked
    // older than the window is given up anyway: do not walk there from the start when the other side never acknowledges
    if sctp.next_tsn - 1 - point > SCTP_WINDOW && tsn_after(sctp.next_tsn - 1, point) {
        point = sctp.next_tsn - 1 - SCTP_WINDOW
    }
    for tsn_after(sctp.next_tsn - 1, point) {
        next: u32 = point + 1
        if rtc.now_ms - sctp.sent_ms[next % SCTP_WINDOW] < SCTP_ABANDON_MS && sctp.next_tsn - next <= SCTP_WINDOW {
            break
        }
        point = next
    }
    if point != sctp.acked && rtc.now_ms - sctp.forward_ms >= SCTP_ABANDON_MS / 2 {
        sctp.forward_ms = rtc.now_ms
        body: [4]byte
        put_u32(body[:], point)
        SctpSendChunk(rtc, sctp.peer_tag, CHUNK_FORWARD_TSN, 0, body[:])
    }
}

@(private)
SctpSend :: proc(rtc: ^WebRtc, data: []byte) {
    sctp: ^Sctp = &rtc.sctp
    header: [12]byte
    put_u32(header[0:], sctp.next_tsn)
    put_u16(header[4:], SCTP_STREAM)
    put_u16(header[6:], 0)
    put_u32(header[8:], PPID_BINARY)
    sctp.sent_ms[sctp.next_tsn % SCTP_WINDOW] = rtc.now_ms
    sctp.next_tsn += 1
    SctpSendChunk(rtc, sctp.peer_tag, CHUNK_DATA, DATA_UNORDERED | DATA_BEGIN | DATA_END, header[:], data)
}

@(private)
SctpAbort :: proc(rtc: ^WebRtc) {
    if rtc.sctp.phase == .ESTABLISHED {
        SctpSendChunk(rtc, rtc.sctp.peer_tag, CHUNK_ABORT, 0, nil)
        rtc.sctp.phase = .CLOSED
    }
}

@(private)
SctpEstablished :: proc(rtc: ^WebRtc) {
    rtc.sctp.phase = .ESTABLISHED
    if rtc.state == .CONNECTING {
        rtc.state = .OPEN
    }
}

// What the other side told about itself in INIT or INIT ACK
@(private)
SctpPeer :: proc(sctp: ^Sctp, body: []byte) {
    sctp.peer_tag = get_u32(body)
    sctp.received = get_u32(body[12:]) - 1
    sctp.ahead = {}
}

@(private)
SctpPacket :: proc(rtc: ^WebRtc, packet: []byte) {
    sctp: ^Sctp = &rtc.sctp
    if len(packet) < SCTP_HEADER + 4 {
        return
    }
    // DTLS has proven that the packet is whole and from the page: the checksum and the ports tell nothing new
    tag: u32 = get_u32(packet[4:])
    rest: []byte = packet[SCTP_HEADER:]
    replied: bool                   // one answer a packet: a datagram full of small questions must not become hundreds of datagrams
    for len(rest) >= 4 && rtc.state != .CLOSED {
        kind: u8 = rest[0]
        flags: u8 = rest[1]
        length: int = int(get_u16(rest[2:]))
        if length < 4 || length > len(rest) {
            break
        }
        body: []byte = rest[4:length]
        rest = rest[min((length + 3) & ~int(3), len(rest)):]
        if kind != CHUNK_INIT && tag != sctp.tag {
            break
        }
        switch kind {
        case CHUNK_INIT:
            if len(body) < 16 || get_u32(body) == 0 || sctp.phase == .ESTABLISHED || replied {
                continue
            }
            replied = true
            SctpPeer(sctp, body)
            // the answer carries a "cookie" that comes back to us; we keep the state ourselves, so it can be anything
            answer: [64]byte
            used: int = SctpInitBody(sctp, answer[:])
            put_u16(answer[used:], 7)           // State Cookie
            put_u16(answer[used + 2:], 8)
            put_u32(answer[used + 4:], sctp.tag)
            SctpSendChunk(rtc, sctp.peer_tag, CHUNK_INIT_ACK, 0, answer[:used + 8])
        case CHUNK_INIT_ACK:
            if len(body) < 16 || sctp.phase != .COOKIE_WAIT {
                continue
            }
            SctpPeer(sctp, body)
            for at := 16; at + 4 <= len(body); {
                parameter: u16 = get_u16(body[at:])
                size: int = int(get_u16(body[at + 2:]))
                if size < 4 || at + size > len(body) {
                    break
                }
                if parameter == 7 {
                    if size - 4 > len(sctp.cookie) {
                        fail(rtc, "an SCTP cookie too large")
                        return
                    }
                    sctp.cookie_length = copy(sctp.cookie[:], body[at + 4:at + size])
                }
                at += (size + 3) & ~int(3)
            }
            sctp.phase, sctp.timer_ms = .COOKIE_ECHOED, rtc.now_ms
            SctpSendChunk(rtc, sctp.peer_tag, CHUNK_COOKIE_ECHO, 0, sctp.cookie[:sctp.cookie_length])
        case CHUNK_COOKIE_ECHO:
            // the cookie of our INIT ACK; a repeated one is answered again, its ACK may have been lost
            if len(body) != 4 || get_u32(body) != sctp.tag || replied {
                continue
            }
            replied = true
            SctpEstablished(rtc)
            SctpSendChunk(rtc, sctp.peer_tag, CHUNK_COOKIE_ACK, 0, nil)
        case CHUNK_COOKIE_ACK:
            if sctp.phase == .COOKIE_ECHOED {
                SctpEstablished(rtc)
            }
        case CHUNK_DATA:
            if len(body) > 12 && sctp.phase == .ESTABLISHED {
                SctpData(rtc, flags, body)
            }
        case CHUNK_SACK:
            if len(body) >= 4 && tsn_after(get_u32(body), sctp.acked) && tsn_after(sctp.next_tsn, get_u32(body)) {
                sctp.acked = get_u32(body)
            }
        case CHUNK_FORWARD_TSN:
            if len(body) >= 4 {
                SctpSkip(sctp, get_u32(body))
                sctp.sack_due = true
            }
        case CHUNK_HEARTBEAT:
            if len(body) <= MESSAGE_MAX && !replied {
                replied = true
                SctpSendChunk(rtc, sctp.peer_tag, CHUNK_HEARTBEAT_ACK, 0, body)
            }
        case CHUNK_SHUTDOWN:
            SctpSendChunk(rtc, sctp.peer_tag, CHUNK_SHUTDOWN_ACK, 0, nil)
            fail(rtc, "the other side closed")
        case CHUNK_ABORT, CHUNK_RECONFIG:
            // a reset of the stream is how a page closes just the channel, which is all there is here
            fail(rtc, "the other side closed")
        }
    }
    if sctp.sack_due && sctp.phase == .ESTABLISHED {
        sctp.sack_due = false
        SctpSendSack(rtc)
    }
}

// Everything up to `point` counts as received, whether it came or not
@(private)
SctpSkip :: proc(sctp: ^Sctp, point: u32) {
    if !tsn_after(point, sctp.received) {
        return
    }
    if point - sctp.received >= SCTP_WINDOW {
        sctp.ahead = {}
    } else {
        for tsn := sctp.received + 1; !tsn_after(tsn, point); tsn += 1 {
            sctp.ahead[tsn % SCTP_WINDOW] = false
        }
    }
    sctp.received = point
    SctpAdvance(sctp)
    for &fragment in sctp.fragments {
        if fragment.used && !tsn_after(fragment.tsn, point) {
            fragment.used = false
        }
    }
}

@(private)
SctpAdvance :: proc(sctp: ^Sctp) {
    for sctp.ahead[(sctp.received + 1) % SCTP_WINDOW] {
        sctp.ahead[(sctp.received + 1) % SCTP_WINDOW] = false
        sctp.received += 1
    }
}

@(private)
SctpData :: proc(rtc: ^WebRtc, flags: u8, body: []byte) {
    sctp: ^Sctp = &rtc.sctp
    tsn: u32 = get_u32(body)
    stream: u16 = get_u16(body[4:])
    protocol: u32 = get_u32(body[8:])
    data: []byte = body[12:]
    sctp.sack_due = true
    if !tsn_after(tsn, sctp.received) || tsn - sctp.received >= SCTP_WINDOW || sctp.ahead[tsn % SCTP_WINDOW] {
        return                  // again, or too far ahead to remember
    }
    sctp.ahead[tsn % SCTP_WINDOW] = true
    SctpAdvance(sctp)
    if stream != SCTP_STREAM || protocol != PPID_BINARY || len(data) > MESSAGE_MAX {
        return
    }
    if flags & (DATA_BEGIN | DATA_END) == DATA_BEGIN | DATA_END {
        deliver(rtc, data)
        return
    }
    SctpReassemble(rtc, tsn, flags, data)
}

// The pieces of a message have numbers one after the other: it is whole when there is a run from a first piece to a last one
@(private)
SctpReassemble :: proc(rtc: ^WebRtc, tsn: u32, flags: u8, data: []byte) {
    sctp: ^Sctp = &rtc.sctp
    slot: ^SctpFragment
    for &fragment in sctp.fragments {
        if !fragment.used {
            slot = &fragment
            break
        }
        if slot == nil || tsn_after(slot.tsn, fragment.tsn) {
            slot = &fragment        // none free: the oldest makes room
        }
    }
    slot.used, slot.tsn, slot.flags = true, tsn, flags
    slot.length = copy(slot.data[:], data)

    find :: proc(sctp: ^Sctp, tsn: u32) -> ^SctpFragment {
        for &fragment in sctp.fragments {
            if fragment.used && fragment.tsn == tsn {
                return &fragment
            }
        }
        return nil
    }
    first: u32 = tsn
    for {
        fragment: ^SctpFragment = find(sctp, first)
        if fragment == nil {
            return
        }
        if fragment.flags & DATA_BEGIN != 0 {
            break
        }
        first -= 1
    }
    message: [MESSAGE_MAX]byte
    length: int
    for at := first; ; at += 1 {
        fragment: ^SctpFragment = find(sctp, at)
        if fragment == nil || length + fragment.length > len(message) {
            return
        }
        length += copy(message[length:], fragment.data[:fragment.length])
        if fragment.flags & DATA_END != 0 {
            for used := first; !tsn_after(used, at); used += 1 {
                find(sctp, used).used = false
            }
            deliver(rtc, message[:length])
            return
        }
    }
}

@(private)
SctpSendSack :: proc(rtc: ^WebRtc) {
    sctp: ^Sctp = &rtc.sctp
    GAPS :: 16
    body: [12 + GAPS * 4]byte
    put_u32(body[0:], sctp.received)
    put_u32(body[4:], 131072)
    count: int
    start: int
    // runs of chunks beyond the first missing one, as offsets from `received`
    for offset in 1 ..= SCTP_WINDOW {
        have: bool = offset < SCTP_WINDOW && sctp.ahead[(sctp.received + u32(offset)) % SCTP_WINDOW]
        if have && start == 0 {
            start = offset
        } else if !have && start != 0 {
            if count < GAPS {
                put_u16(body[12 + count * 4:], u16(start))
                put_u16(body[14 + count * 4:], u16(offset - 1))
                count += 1
            }
            start = 0
        }
    }
    put_u16(body[8:], u16(count))
    SctpSendChunk(rtc, sctp.peer_tag, CHUNK_SACK, 0, body[:12 + count * 4])
}

// ============================================================ tests

@(test)
Crc32cKnownAnswerTest :: proc(t: ^testing.T) {
    digits: string = "123456789"
    testing.expect_value(t, crc32c(transmute([]byte)digits), u32(0xE3069283))
}

// Pieces of a message in any order give the message, once
@(test)
FragmentsTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    rtc.sctp.phase, rtc.sctp.tag, rtc.sctp.received = .ESTABLISHED, 7, 99
    send :: proc(rtc: ^WebRtc, tsn: u32, flags: u8, text: string) {
        body: [64]byte
        put_u32(body[0:], tsn)
        put_u32(body[8:], PPID_BINARY)
        length: int = 12 + copy(body[12:], text)
        SctpData(rtc, flags, body[:length])
    }
    send(rtc, 102, DATA_END, "three")
    send(rtc, 100, DATA_BEGIN, "one ")
    testing.expect_value(t, rtc.inbox_count, 0)
    send(rtc, 101, 0, "two ")
    send(rtc, 101, 0, "two ")
    buffer: [64]byte
    length: int = WebRtcReceive(rtc, buffer[:])
    testing.expect_value(t, string(buffer[:length]), "one two three")
    testing.expect_value(t, WebRtcReceive(rtc, buffer[:]), 0)
    testing.expect_value(t, rtc.sctp.received, u32(102))
}

// One datagram full of questions gets one answer
@(test)
OneAnswerAPacketTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    sent: int
    rtc.output = {user = &sent, send = proc(user: rawptr, to: net.Endpoint, data: []byte) { (cast(^int)user)^ += 1 }}
    rtc.has_remote, rtc.state, rtc.dtls.phase = true, .OPEN, .CONNECTED
    rtc.sctp.phase, rtc.sctp.tag = .ESTABLISHED, 7
    packet: [SCTP_HEADER + 40 * 8]byte
    put_u32(packet[4:], 7)
    for i in 0 ..< 40 {
        at: int = SCTP_HEADER + i * 8
        packet[at] = CHUNK_HEARTBEAT
        put_u16(packet[at + 2:], 8)
    }
    SctpPacket(rtc, packet[:])
    testing.expect_value(t, sent, 1)
}

// SCTP is set up by the cookie we gave out, not by any packet that says so
@(test)
SctpCookieTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    rtc.state, rtc.sctp.phase, rtc.sctp.tag = .CONNECTING, .COOKIE_WAIT, 0x01020305
    packet: [SCTP_HEADER + 8]byte
    put_u32(packet[4:], rtc.sctp.tag)
    packet[SCTP_HEADER] = CHUNK_COOKIE_ACK                      // nothing was echoed
    put_u16(packet[SCTP_HEADER + 2:], 4)
    SctpPacket(rtc, packet[:SCTP_HEADER + 4])
    testing.expect_value(t, rtc.sctp.phase, SctpPhase.COOKIE_WAIT)
    packet[SCTP_HEADER] = CHUNK_COOKIE_ECHO
    put_u16(packet[SCTP_HEADER + 2:], 8)
    put_u32(packet[SCTP_HEADER + 4:], 0xDEADBEEF)               // not ours
    SctpPacket(rtc, packet[:])
    testing.expect_value(t, rtc.sctp.phase, SctpPhase.COOKIE_WAIT)
    put_u32(packet[SCTP_HEADER + 4:], rtc.sctp.tag)
    SctpPacket(rtc, packet[:])
    testing.expect_value(t, rtc.sctp.phase, SctpPhase.ESTABLISHED)
}
