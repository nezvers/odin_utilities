#+build !js
package webrtc

// What can be checked without a browser: the known answers, the descriptions, and that no bytes of a stranger can make a parser fall
// over. The connection itself is tested against real browsers: `odin run tool/webcheck` in p2p.

import "core:fmt"
import "core:math/rand"
import "core:net"
import "core:strings"
import "core:testing"

OFFER :: "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" +
    "a=candidate:1 1 udp 2113937151 9f0c2a1e-1111-2222.local 50000 typ host\r\na=candidate:2 1 UDP 1677729535 203.0.113.7 46154 typ srflx raddr 0.0.0.0 rport 0\r\n" +
    "a=ice-ufrag:abcd\r\na=ice-pwd:0123456789012345678901\r\n" +
    "a=fingerprint:sha-256 00:01:02:03:04:05:06:07:08:09:0A:0B:0C:0D:0E:0F:10:11:12:13:14:15:16:17:18:19:1A:1B:1C:1D:1E:1F\r\na=setup:actpass\r\na=mid:0\r\na=sctp-port:5000\r\n"

@(test)
Crc32cKnownAnswerTest :: proc(t: ^testing.T) {
    digits: string = "123456789"
    testing.expect_value(t, crc32c(transmute([]byte)digits), u32(0xE3069283))
}

@(test)
OfferAndAnswerTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    offer: string = OFFER
    addresses: [1]net.Endpoint = {{address = net.IP4_Address{192, 168, 1, 5}, port = 7000}}
    testing.expect(t, WebRtcInit(rtc, transmute([]byte)offer, addresses[:], {}, 0))
    testing.expect_value(t, rtc.candidate_count, 1)             // the ".local" name is skipped
    testing.expect_value(t, rtc.candidates[0].port, 46154)
    testing.expect_value(t, rtc.fingerprint[31], u8(0x1F))
    answer: string = string(WebRtcAnswer(rtc))
    testing.expect(t, strings.contains(answer, "a=setup:active\r\n"))
    testing.expect(t, strings.contains(answer, "192.168.1.5 7000 typ host\r\n"))
    testing.expect(t, strings.contains(answer, "a=ice-lite\r\n"))

    nonsense: string = "v=0\r\nm=audio 9 RTP/AVP 0\r\n"
    testing.expect(t, !WebRtcInit(rtc, transmute([]byte)nonsense, nil, {}, 0))
    testing.expect_value(t, rtc.state, State.CLOSED)
}

// A check signed with our password is answered and its sender is trusted with the rest, another is not
@(test)
StunTrustsOnlyTheSignedTest :: proc(t: ^testing.T) {
    rtc, stranger: ^WebRtc = new(WebRtc), new(WebRtc)
    defer { free(rtc); free(stranger) }
    sent: int
    output: Output = {user = &sent, send = proc(user: rawptr, to: net.Endpoint, data: []byte) { (cast(^int)user)^ += 1 }}
    offer: string = OFFER
    testing.expect(t, WebRtcInit(rtc, transmute([]byte)offer, nil, output, 0))
    testing.expect(t, WebRtcInit(stranger, transmute([]byte)offer, nil, {user = nil, send = nil}, 0))

    // the page's check: our password, "ours:theirs"
    check: [128]byte
    put_u16(check[0:], STUN_REQUEST)
    put_u32(check[4:], STUN_COOKIE)
    length: int = STUN_HEADER
    username: [13]byte
    copy(username[:], rtc.ufrag[:])
    copy(username[8:], ":abcd")
    StunAttribute(check[:], &length, ATTRIBUTE_USERNAME, username[:])
    StunAttribute(check[:], &length, ATTRIBUTE_USE_CANDIDATE, nil)
    StunFinish(check[:], &length, rtc.password[:])
    from: net.Endpoint = {address = net.IP4_Address{203, 0, 113, 7}, port = 1000}

    testing.expect(t, !WebRtcDatagram(stranger, from, check[:length], 0))       // not its user name
    testing.expect(t, WebRtcDatagram(rtc, from, check[:length], 0))
    testing.expect_value(t, sent, 1)
    testing.expect(t, rtc.nominated && is_validated(rtc, from))

    check[length - 12] ~= 1             // the signature
    other: net.Endpoint = {address = net.IP4_Address{203, 0, 113, 8}, port = 1000}
    WebRtcDatagram(rtc, other, check[:length], 0)
    testing.expect_value(t, sent, 1)
    testing.expect(t, !is_validated(rtc, other))
    // and DTLS from an address that proved nothing is not even looked at
    hello: [20]byte = {0 = RECORD_HANDSHAKE}
    testing.expect(t, !WebRtcDatagram(rtc, other, hello[:], 0))
}

// Random and cut off input at every layer: nothing may index past an end
@(test)
RandomInputTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    offer: string = OFFER
    data: [1200]byte
    for round in 0 ..< 4000 {
        if round % 200 == 0 {
            testing.expect(t, WebRtcInit(rtc, transmute([]byte)offer, nil, {}, 0))
        }
        rtc.state = .CONNECTING
        for &value in data {
            value = byte(rand.uint32())
        }
        length: int = rand.int_max(len(data))

        // STUN with a right header
        if length >= STUN_HEADER {
            put_u16(data[0:], STUN_REQUEST if round & 1 == 0 else STUN_SUCCESS)
            put_u16(data[2:], u16(length - STUN_HEADER))
            put_u32(data[4:], STUN_COOKIE)
            StunHandle(rtc, {}, data[:length])
        }
        // a DTLS record holding a handshake message of random sizes
        data[0] = RECORD_HANDSHAKE
        put_u16(data[3:], 0)
        put_u16(data[11:], u16(max(length - RECORD_HEADER, 0)))
        if round & 3 != 0 {
            data[RECORD_HEADER] = byte(rand.int_max(21))
            put_u24(data[RECORD_HEADER + 1:], rand.int_max(300))
            put_u16(data[RECORD_HEADER + 4:], rtc.dtls.expected)
            put_u24(data[RECORD_HEADER + 6:], rand.int_max(40) if round & 4 == 0 else 0)
            put_u24(data[RECORD_HEADER + 9:], rand.int_max(300))
        }
        rtc.dtls.phase = .HELLO_SENT
        DtlsDatagram(rtc, data[:length])

        // SCTP with the right tag and a plausible first chunk
        rtc.state = .OPEN
        rtc.sctp.phase = .ESTABLISHED if round & 1 == 0 else .COOKIE_WAIT
        put_u32(data[4:], rtc.sctp.tag)
        KINDS := [?]byte{CHUNK_DATA, CHUNK_INIT, CHUNK_INIT_ACK, CHUNK_SACK, CHUNK_HEARTBEAT, CHUNK_COOKIE_ECHO, CHUNK_FORWARD_TSN, 63}
        data[SCTP_HEADER] = KINDS[rand.int_max(len(KINDS))]
        put_u16(data[SCTP_HEADER + 2:], u16(rand.int_max(length + 8)))
        if data[SCTP_HEADER] == CHUNK_DATA && round & 2 == 0 {
            put_u32(data[SCTP_HEADER + 4:], rtc.sctp.received + u32(rand.int_max(8)))
            put_u16(data[SCTP_HEADER + 8:], SCTP_STREAM)
            put_u32(data[SCTP_HEADER + 12:], PPID_BINARY)
        }
        SctpPacket(rtc, data[:length])
        buffer: [MESSAGE_MAX]byte
        for WebRtcReceive(rtc, buffer[:]) > 0 {}
        free_all(context.temp_allocator)
    }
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

// The addresses in an offer are where our checks go: not the same one over and over, and none that cannot be a page elsewhere
@(test)
CandidatesAreFilteredTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    builder: strings.Builder
    defer strings.builder_destroy(&builder)
    strings.write_string(&builder, OFFER)
    line :: proc(builder: ^strings.Builder, address: string, port: int) {
        fmt.sbprintf(builder, "a=candidate:3 1 udp 1 %s %d typ host\r\n", address, port)
    }
    for address in ([?]string{"127.0.0.1", "0.0.0.0", "224.0.0.1", "255.255.255.255", "::1", "::", "ff02::1", "::ffff:127.0.0.1"}) {
        line(&builder, address, 9000)
    }
    for _ in 0 ..< 5 {
        line(&builder, "203.0.113.7", 46154)
    }
    line(&builder, "192.168.1.20", 5000)        // the same network is fine
    offer: string = strings.to_string(builder)
    testing.expect(t, WebRtcInit(rtc, transmute([]byte)offer, nil, {}, 0))
    testing.expect_value(t, rtc.candidate_count, 2)
    for i in 0 ..< 40 {
        line(&builder, "198.51.100.9", 1000 + i)
    }
    offer = strings.to_string(builder)
    testing.expect(t, WebRtcInit(rtc, transmute([]byte)offer, nil, {}, 0))
    testing.expect_value(t, rtc.candidate_count, CANDIDATES)
    testing.expect(t, CANDIDATES <= 8)

    // a user name goes into every check: a long one is not an offer of a browser
    long, _ := strings.replace(OFFER, "a=ice-ufrag:abcd", fmt.tprintf("a=ice-ufrag:%s", strings.repeat("u", 200, context.temp_allocator)), 1, context.temp_allocator)
    testing.expect(t, !WebRtcInit(rtc, transmute([]byte)long, nil, {}, 0))
}

// A signed check as the page makes it
check_of :: proc(rtc: ^WebRtc, buffer: []byte, transaction: u8) -> []byte {
    put_u16(buffer[0:], STUN_REQUEST)
    put_u32(buffer[4:], STUN_COOKIE)
    buffer[8] = transaction
    length: int = STUN_HEADER
    username: [13]byte
    copy(username[:], rtc.ufrag[:])
    copy(username[8:], ":abcd")
    StunAttribute(buffer, &length, ATTRIBUTE_USERNAME, username[:])
    StunAttribute(buffer, &length, ATTRIBUTE_USE_CANDIDATE, nil)
    StunFinish(buffer, &length, rtc.password[:])
    return buffer[:length]
}

// The signature does not cover where a check came from: one seen on the way and sent again from elsewhere must not move us there
@(test)
ReplayedCheckDoesNotMoveUsTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    offer: string = OFFER
    testing.expect(t, WebRtcInit(rtc, transmute([]byte)offer, nil, {send = proc(user: rawptr, to: net.Endpoint, data: []byte) {}}, 0))
    at :: proc(host: u8) -> net.Endpoint { return {address = net.IP4_Address{203, 0, 113, host}, port = 1000} }
    buffer: [128]byte
    WebRtcDatagram(rtc, at(1), check_of(rtc, buffer[:], 1), 0)
    WebRtcDatagram(rtc, at(2), check_of(rtc, buffer[:], 1), 0)
    testing.expect_value(t, rtc.remote, at(1))
    testing.expect(t, !is_validated(rtc, at(2)))

    // a page that really moves signs a new check; however often it does, the newest address counts
    for host in u8(10) ..< 30 {
        WebRtcDatagram(rtc, at(host), check_of(rtc, buffer[:], host), 0)
        testing.expect_value(t, rtc.remote, at(host))
        testing.expect(t, is_validated(rtc, at(host)))
    }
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

// A copy of an encrypted record is not taken a second time
@(test)
DtlsReplayTest :: proc(t: ^testing.T) {
    Wire :: struct { count, length: int, last: [1500]byte }
    wire: ^Wire = new(Wire)
    rtc: ^WebRtc = new(WebRtc)
    defer { free(wire); free(rtc) }
    rtc.output = {user = wire, send = proc(user: rawptr, to: net.Endpoint, data: []byte) {
        wire: ^Wire = cast(^Wire)user
        wire.count += 1
        wire.length = copy(wire.last[:], data)
    }}
    // one key both ways, so that what is sealed here can be opened here
    rtc.has_remote, rtc.state, rtc.dtls.phase, rtc.dtls.has_keys = true, .OPEN, .CONNECTED, true
    rtc.sctp.phase, rtc.sctp.tag = .ESTABLISHED, 7
    heartbeat: [SCTP_HEADER + 8]byte
    put_u32(heartbeat[4:], 7)
    heartbeat[SCTP_HEADER] = CHUNK_HEARTBEAT
    put_u16(heartbeat[SCTP_HEADER + 2:], 8)
    records: [3][100]byte
    lengths: [3]int
    for &record, i in records {
        DtlsSendRecord(rtc, RECORD_DATA, 1, heartbeat[:])
        lengths[i] = copy(record[:], wire.last[:wire.length])
    }
    take :: proc(rtc: ^WebRtc, wire: ^Wire, record: []byte) -> bool {
        before: int = wire.count
        DtlsDatagram(rtc, record)
        return wire.count > before
    }
    testing.expect(t, take(rtc, wire, records[1][:lengths[1]]))
    testing.expect(t, !take(rtc, wire, records[1][:lengths[1]]))
    testing.expect(t, take(rtc, wire, records[0][:lengths[0]]))     // late is fine, once
    testing.expect(t, !take(rtc, wire, records[0][:lengths[0]]))
    testing.expect(t, take(rtc, wire, records[2][:lengths[2]]))
}

// The handshake takes no orders from what anybody could have sent, and its messages only in their order
@(test)
DtlsHandshakeIsStrictTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    rtc.dtls.phase = .HELLO_SENT
    alert: [RECORD_HEADER + 2]byte
    alert[0] = RECORD_ALERT
    alert[12], alert[13], alert[14] = 2, 2, 40          // length 2; fatal, handshake_failure, not encrypted
    DtlsDatagram(rtc, alert[:])
    testing.expect_value(t, rtc.state, State.CONNECTING)

    DtlsMessage(rtc, HANDSHAKE_CERTIFICATE_REQUEST, 0, nil)
    testing.expect_value(t, rtc.state, State.CLOSED)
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
