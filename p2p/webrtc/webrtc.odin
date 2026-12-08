#+build !js
// Just enough of WebRTC for a desktop program to answer a web page that opens a data channel: ICE-lite (RFC 8445), DTLS 1.2 as the
// client (RFC 6347), SCTP (RFC 9260, 3758) with one unordered, never resent channel (id 0, "negotiated", so no DCEP). Audio, video,
// offering, TURN and ordered or reliable channels are not here.
//
// It owns no socket: datagrams from the program's socket go into WebRtcDatagram, what it sends goes out through `Output`.
//
//   WebRtcInit(rtc, offer, my_addresses, output, now) -> WebRtcAnswer(rtc) goes back to the page, by any means that cannot be tampered with:
//   it carries the password and the certificate fingerprint of each side, which is all the trust there is.
package webrtc

import "base:runtime"
import "core:crypto"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:fmt"
import "core:math/rand"
import "core:testing"

SDP_MAX :: 4096
DATAGRAM_MAX :: 1200
MESSAGE_MAX :: 1200             // the longest message taken or sent
INBOX :: 64
CANDIDATES :: 8
VALIDATED :: 8
SEEN_CHECKS :: 32               // checks remembered, so that a copy of one does not work from another address
ICE_TEXT_MAX :: 64              // user name and password of an offer (browsers use 4 to 32); they go into every check
CHECK_MS :: 500                 // our connectivity checks, which open the way through our own router
CHECKS :: 30

State :: enum {
    CONNECTING,
    OPEN,
    CLOSED,                     // failed or ended, for good
}

Output :: struct {
    user: rawptr,
    send: proc(user: rawptr, to: net.Endpoint, data: []byte),
}

SeenCheck :: struct {
    transaction: [12]byte,
    from: net.Endpoint,
}

// About 200 KB: allocate it, do not put it on the stack.
WebRtc :: struct {
    output: Output,
    state: State,
    failure: string,            // why it closed
    ufrag: [8]byte,
    password: [24]byte,
    remote_ufrag: [ICE_TEXT_MAX]byte,
    remote_ufrag_length: int,
    remote_password: [ICE_TEXT_MAX]byte,
    remote_password_length: int,
    fingerprint: [32]byte,      // SHA-256 of the page's certificate, from its offer
    candidates: [CANDIDATES]net.Endpoint,
    candidate_count: int,
    validated: [VALIDATED]net.Endpoint,     // addresses that proved to know the password: only their datagrams are read further
    validated_count: int,
    validated_next: int,        // the next one to give up when all places are taken
    seen: [SEEN_CHECKS]SeenCheck,
    seen_count: int,
    remote: net.Endpoint,       // where we send to
    has_remote: bool,
    nominated: bool,
    transaction: [12]byte,
    check_ms: i64,
    checks: int,
    now_ms: i64,
    answer: [SDP_MAX]byte,
    answer_length: int,
    dtls: Dtls,
    sctp: Sctp,
    inbox: [INBOX][MESSAGE_MAX]byte,
    inbox_length: [INBOX]int,
    inbox_head: int,
    inbox_count: int,
}

// Reads the page's offer and makes the answer. `addresses` are where this program can be reached (its socket). False: not an offer of a
// data channel, or no random numbers.
WebRtcInit :: proc(rtc: ^WebRtc, offer: []byte, addresses: []net.Endpoint, output: Output, now_ms: i64) -> bool {
    rtc^ = {}
    rtc.output, rtc.now_ms, rtc.check_ms = output, now_ms, now_ms - CHECK_MS
    mid: string
    if !SdpParseOffer(rtc, string(offer), &mid) {
        rtc.state, rtc.failure = .CLOSED, "not an offer of a data channel"
        return false
    }
    random_text(rtc.ufrag[:])
    random_text(rtc.password[:])
    crypto.rand_bytes(rtc.transaction[:])
    if !DtlsInit(rtc) {
        rtc.state, rtc.failure = .CLOSED, "no certificate could be made"
        return false
    }
    SctpInit(&rtc.sctp)
    SdpAnswer(rtc, mid, addresses)
    return true
}

WebRtcAnswer :: proc(rtc: ^WebRtc) -> []byte {
    return rtc.answer[:rtc.answer_length]
}

WebRtcState :: proc(rtc: ^WebRtc) -> State {
    return rtc.state
}

// A datagram of the program's socket. True: it was for this connection (and is used up).
WebRtcDatagram :: proc(rtc: ^WebRtc, from: net.Endpoint, data: []byte, now_ms: i64) -> bool {
    rtc.now_ms = now_ms
    if len(data) == 0 || rtc.state == .CLOSED {
        return false
    }
    if data[0] < 4 {
        return StunHandle(rtc, from, data)
    }
    if data[0] < 20 || data[0] > 63 || !is_validated(rtc, from) {
        return false
    }
    DtlsDatagram(rtc, data)
    return true
}

// Call every frame: the checks, the handshake and what has to be said again.
WebRtcUpdate :: proc(rtc: ^WebRtc, now_ms: i64) {
    rtc.now_ms = now_ms
    if rtc.state == .CLOSED {
        return
    }
    if rtc.state == .CONNECTING && rtc.checks < CHECKS && now_ms - rtc.check_ms >= CHECK_MS {
        rtc.check_ms = now_ms
        rtc.checks += 1
        for candidate in rtc.candidates[:rtc.candidate_count] {
            StunSendCheck(rtc, candidate)
        }
    }
    DtlsUpdate(rtc)
    SctpUpdate(rtc)
}

// One message through the channel, at most MESSAGE_MAX bytes; it may be lost or overtake another, like a UDP datagram.
WebRtcSend :: proc(rtc: ^WebRtc, data: []byte) -> bool {
    if rtc.state != .OPEN || len(data) == 0 || len(data) > MESSAGE_MAX {
        return false
    }
    SctpSend(rtc, data)
    return true
}

// The next message that arrived, 0: none.
WebRtcReceive :: proc(rtc: ^WebRtc, buffer: []byte) -> int {
    if rtc.inbox_count == 0 {
        return 0
    }
    length: int = copy(buffer, rtc.inbox[rtc.inbox_head][:rtc.inbox_length[rtc.inbox_head]])
    rtc.inbox_head = (rtc.inbox_head + 1) % INBOX
    rtc.inbox_count -= 1
    return length
}

// Tells the page. The caller frees the memory.
WebRtcClose :: proc(rtc: ^WebRtc) {
    if rtc.state == .OPEN {
        SctpAbort(rtc)
    }
    DtlsClose(rtc)
    rtc.state = .CLOSED
}

@(private)
deliver :: proc(rtc: ^WebRtc, data: []byte) {
    if rtc.inbox_count >= INBOX || len(data) > MESSAGE_MAX {
        return                  // the channel may lose a message
    }
    slot: int = (rtc.inbox_head + rtc.inbox_count) % INBOX
    rtc.inbox_length[slot] = copy(rtc.inbox[slot][:], data)
    rtc.inbox_count += 1
}

@(private)
fail :: proc(rtc: ^WebRtc, why: string) {
    if rtc.state != .CLOSED {
        rtc.state, rtc.failure = .CLOSED, why
    }
}

@(private)
send_datagram :: proc(rtc: ^WebRtc, data: []byte) {
    if rtc.has_remote && rtc.output.send != nil {
        rtc.output.send(rtc.output.user, rtc.remote, data)
    }
}

@(private)
is_validated :: proc(rtc: ^WebRtc, from: net.Endpoint) -> bool {
    for endpoint in rtc.validated[:rtc.validated_count] {
        if endpoint == from {
            return true
        }
    }
    return false
}

// Letters and digits, as ICE wants its user name and password
@(private)
random_text :: proc(out: []byte) {
    ALPHABET := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    crypto.rand_bytes(out)
    for &value in out {
        value = ALPHABET[value & 63]
    }
}

// ---------------------------------------------------------------------------------------------------------------- the descriptions

@(private)
SdpParseOffer :: proc(rtc: ^WebRtc, offer: string, mid: ^string) -> bool {
    rest: string = offer
    data_channel, has_fingerprint: bool
    mid^ = "0"
    for line in strings.split_lines_iterator(&rest) {
        data_channel ||= strings.has_prefix(line, "m=application ") && strings.contains(line, "webrtc-datachannel")
        if value, ok := after(line, "a=ice-ufrag:"); ok && len(value) <= ICE_TEXT_MAX {
            rtc.remote_ufrag_length = copy(rtc.remote_ufrag[:], value)
        }
        if value, ok := after(line, "a=ice-pwd:"); ok && len(value) <= ICE_TEXT_MAX {
            rtc.remote_password_length = copy(rtc.remote_password[:], value)
        }
        if value, ok := after(line, "a=mid:"); ok && len(value) <= 32 {
            mid^ = value
        }
        if value, ok := after(line, "a=fingerprint:sha-256 "); ok {
            has_fingerprint = parse_fingerprint(value, rtc.fingerprint[:])
        }
        if value, ok := after(line, "a=candidate:"); ok {
            SdpCandidate(rtc, value)
        }
    }
    return data_channel && has_fingerprint && rtc.remote_ufrag_length > 0 && rtc.remote_password_length > 0
}

// foundation component transport priority address port "typ" type ...
@(private)
SdpCandidate :: proc(rtc: ^WebRtc, line: string) {
    rest: string = line
    fields: [6]string
    count: int
    for count < len(fields) {
        field := strings.split_iterator(&rest, " ") or_break
        fields[count] = field
        count += 1
    }
    if count < len(fields) || fields[1] != "1" || !strings.equal_fold(fields[2], "udp") || rtc.candidate_count >= CANDIDATES {
        return
    }
    // a page hides its local addresses behind "name.local": those are skipped, the page's own checks reach us anyway
    address: net.Address = net.parse_address(fields[4])
    port, port_ok := strconv.parse_int(fields[5], 10)
    if address == nil || !port_ok || port <= 0 || port > 65535 || !candidate_address(address) {
        return
    }
    for known in rtc.candidates[:rtc.candidate_count] {
        if known.address == address && known.port == port {
            return              // twice in the list would be twice the packets there
        }
    }
    rtc.candidates[rtc.candidate_count] = {address = address, port = port}
    rtc.candidate_count += 1
}

// Could a page on another computer be there? Not this computer itself, a group of computers or nowhere.
@(private)
candidate_address :: proc(address: net.Address) -> bool {
    switch a in address {
    case net.IP4_Address:
        return a[0] != 0 && a[0] != 127 && a[0] < 224
    case net.IP6_Address:
        // zero in the first five groups: unspecified, loopback and the IPv4 addresses in IPv6 clothes
        return u16(a[0]) < 0xff00 && (a[0] != 0 || a[1] != 0 || a[2] != 0 || a[3] != 0 || a[4] != 0)
    }
    return false
}

@(private)
after :: proc(line, prefix: string) -> (rest: string, ok: bool) {
    if !strings.has_prefix(line, prefix) {
        return
    }
    return strings.trim_space(line[len(prefix):]), true
}

// "AB:CD:..." into bytes
@(private)
parse_fingerprint :: proc(text: string, out: []byte) -> bool {
    if len(text) != len(out) * 3 - 1 {
        return false
    }
    for &value, i in out {
        number, ok := strconv.parse_uint(text[i * 3:i * 3 + 2], 16)
        if !ok {
            return false
        }
        value = byte(number)
    }
    return true
}

@(private)
SdpAnswer :: proc(rtc: ^WebRtc, mid: string, addresses: []net.Endpoint) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    builder: strings.Builder = strings.builder_from_bytes(rtc.answer[:])
    session: [8]byte
    crypto.rand_bytes(session[:])
    id: u64
    for value in session[:7] {
        id = id << 8 | u64(value)
    }
    strings.write_string(&builder, "v=0\r\no=- ")
    strings.write_u64(&builder, id)
    strings.write_string(&builder, " 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE ")
    strings.write_string(&builder, mid)
    // "lite": the page does the choosing of the path, we only answer (and knock, to open our own router)
    strings.write_string(&builder, "\r\na=ice-lite\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\na=mid:")
    strings.write_string(&builder, mid)
    strings.write_string(&builder, "\r\na=ice-ufrag:")
    strings.write_string(&builder, string(rtc.ufrag[:]))
    strings.write_string(&builder, "\r\na=ice-pwd:")
    strings.write_string(&builder, string(rtc.password[:]))
    strings.write_string(&builder, "\r\na=fingerprint:sha-256 ")
    HEX := "0123456789ABCDEF"
    for value, i in rtc.dtls.certificate_hash {
        if i > 0 {
            strings.write_byte(&builder, ':')
        }
        strings.write_byte(&builder, HEX[value >> 4])
        strings.write_byte(&builder, HEX[value & 15])
    }
    // "active": we start DTLS
    strings.write_string(&builder, "\r\na=setup:active\r\na=sctp-port:5000\r\na=max-message-size:1200\r\n")
    priority: int = 2130706431
    for endpoint, i in addresses {
        if len(builder.buf) > SDP_MAX - 160 {
            break
        }
        text: string = net.address_to_string(endpoint.address, context.temp_allocator)
        strings.write_string(&builder, "a=candidate:")
        strings.write_int(&builder, i + 1)
        strings.write_string(&builder, " 1 udp ")
        strings.write_int(&builder, priority - i * 256)
        strings.write_byte(&builder, ' ')
        strings.write_string(&builder, text)
        strings.write_byte(&builder, ' ')
        strings.write_int(&builder, endpoint.port)
        strings.write_string(&builder, " typ host\r\n")
    }
    strings.write_string(&builder, "a=end-of-candidates\r\n")
    rtc.answer_length = len(builder.buf)
}

// ============================================================ tests

OFFER :: "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n" +
    "a=candidate:1 1 udp 2113937151 9f0c2a1e-1111-2222.local 50000 typ host\r\na=candidate:2 1 UDP 1677729535 203.0.113.7 46154 typ srflx raddr 0.0.0.0 rport 0\r\n" +
    "a=ice-ufrag:abcd\r\na=ice-pwd:0123456789012345678901\r\n" +
    "a=fingerprint:sha-256 00:01:02:03:04:05:06:07:08:09:0A:0B:0C:0D:0E:0F:10:11:12:13:14:15:16:17:18:19:1A:1B:1C:1D:1E:1F\r\na=setup:actpass\r\na=mid:0\r\na=sctp-port:5000\r\n"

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
