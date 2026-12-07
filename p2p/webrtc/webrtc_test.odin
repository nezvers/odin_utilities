#+build !js
package webrtc

// What can be checked without a browser: the known answers, the descriptions, and that no bytes of a stranger can make a parser fall
// over. The connection itself is tested against real browsers: `odin run tool/webcheck` in p2p.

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
