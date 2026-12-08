#+build !js
package webrtc

// The connectivity checks of ICE: STUN binding requests (RFC 8489) signed with the password of the side that receives them. Ours are
// answered here; our own only serve to open our router for the page's packets.

import "core:crypto"
import "core:crypto/hmac"
import "core:hash"
import "core:net"
import "core:testing"

STUN_HEADER :: 20
STUN_COOKIE :: u32(0x2112A442)
STUN_REQUEST :: 0x0001
STUN_SUCCESS :: 0x0101
ATTRIBUTE_USERNAME :: 0x0006
ATTRIBUTE_INTEGRITY :: 0x0008
ATTRIBUTE_XOR_MAPPED :: 0x0020
ATTRIBUTE_PRIORITY :: 0x0024
ATTRIBUTE_USE_CANDIDATE :: 0x0025
ATTRIBUTE_FINGERPRINT :: 0x8028
ATTRIBUTE_ICE_CONTROLLED :: 0x8029
INTEGRITY_SIZE :: 20

@(private)
StunHandle :: proc(rtc: ^WebRtc, from: net.Endpoint, data: []byte) -> bool {
    if len(data) < STUN_HEADER || len(data) > DATAGRAM_MAX || get_u32(data[4:]) != STUN_COOKIE || STUN_HEADER + int(get_u16(data[2:])) != len(data) {
        return false
    }
    kind: u16 = get_u16(data)
    username: []byte
    integrity_at: int = -1
    use_candidate: bool
    for at := STUN_HEADER; at + 4 <= len(data); {
        attribute: u16 = get_u16(data[at:])
        length: int = int(get_u16(data[at + 2:]))
        if at + 4 + length > len(data) {
            return false
        }
        value: []byte = data[at + 4:at + 4 + length]
        switch attribute {
        case ATTRIBUTE_USERNAME:
            username = value
        case ATTRIBUTE_USE_CANDIDATE:
            use_candidate = true
        case ATTRIBUTE_INTEGRITY:
            if length == INTEGRITY_SIZE {
                integrity_at = at
            }
        }
        if integrity_at >= 0 {
            break               // what follows is not signed
        }
        at += 4 + (length + 3) & ~int(3)
    }

    switch kind {
    case STUN_REQUEST:
        // "ours:theirs": a request for another connection (or something else on this socket) is not ours to take
        if len(username) <= len(rtc.ufrag) || string(username[:len(rtc.ufrag)]) != string(rtc.ufrag[:]) || username[len(rtc.ufrag)] != ':' {
            return false
        }
        if integrity_at < 0 || !StunVerify(data, integrity_at, rtc.password[:]) {
            return true
        }
        if StunReplayed(rtc, data[8:20], from) {
            return true
        }
        StunValidate(rtc, from)
        // the address the page nominates is the one it listens on; before that any checked one will do
        if use_candidate || !rtc.nominated {
            rtc.remote, rtc.has_remote = from, true
            rtc.nominated ||= use_candidate
        }
        StunSendResponse(rtc, from, data[8:20])
        return true
    case STUN_SUCCESS:
        if string(data[8:20]) != string(rtc.transaction[:]) {
            return false
        }
        if integrity_at >= 0 && StunVerify(data, integrity_at, rtc.remote_password[:rtc.remote_password_length]) {
            StunValidate(rtc, from)
            if !rtc.has_remote {
                rtc.remote, rtc.has_remote = from, true
            }
        }
        return true
    }
    return false
}

// The signature does not cover the address, so someone who sees a check can send it again from another one. The page repeats a check from
// where it sent it first; the same check from elsewhere is a copy.
@(private)
StunReplayed :: proc(rtc: ^WebRtc, transaction: []byte, from: net.Endpoint) -> bool {
    for &seen in rtc.seen[:min(rtc.seen_count, SEEN_CHECKS)] {
        if string(seen.transaction[:]) == string(transaction) {
            return seen.from != from
        }
    }
    slot: ^SeenCheck = &rtc.seen[rtc.seen_count % SEEN_CHECKS]
    copy(slot.transaction[:], transaction)
    slot.from = from
    rtc.seen_count += 1
    return false
}

// When all places are taken the oldest goes, but never the one we are sending to
@(private)
StunValidate :: proc(rtc: ^WebRtc, from: net.Endpoint) {
    if is_validated(rtc, from) {
        return
    }
    if rtc.validated_count < VALIDATED {
        rtc.validated[rtc.validated_count] = from
        rtc.validated_count += 1
        return
    }
    if rtc.has_remote && rtc.validated[rtc.validated_next] == rtc.remote {
        rtc.validated_next = (rtc.validated_next + 1) % VALIDATED
    }
    rtc.validated[rtc.validated_next] = from
    rtc.validated_next = (rtc.validated_next + 1) % VALIDATED
}

// The signature covers the message up to the attribute, with the length in the header ending right after it
@(private)
StunSignature :: proc(message: []byte, integrity_at: int, password: []byte, out: []byte) {
    copied: [DATAGRAM_MAX]byte
    copy(copied[:integrity_at], message)
    put_u16(copied[2:], u16(integrity_at - STUN_HEADER + 4 + INTEGRITY_SIZE))
    hmac.sum(.Insecure_SHA1, out, copied[:integrity_at], password)
}

@(private)
StunVerify :: proc(message: []byte, integrity_at: int, password: []byte) -> bool {
    expected: [INTEGRITY_SIZE]byte
    StunSignature(message, integrity_at, password, expected[:])
    return crypto.compare_constant_time(expected[:], message[integrity_at + 4:integrity_at + 4 + INTEGRITY_SIZE]) == 1
}

@(private)
StunAttribute :: proc(buffer: []byte, length: ^int, attribute: u16, value: []byte) {
    put_u16(buffer[length^:], attribute)
    put_u16(buffer[length^ + 2:], u16(len(value)))
    copy(buffer[length^ + 4:], value)
    length^ += 4 + (len(value) + 3) & ~int(3)
}

// Signature and checksum, then the whole length
@(private)
StunFinish :: proc(buffer: []byte, length: ^int, password: []byte) {
    signature: [INTEGRITY_SIZE]byte
    StunSignature(buffer, length^, password, signature[:])
    StunAttribute(buffer, length, ATTRIBUTE_INTEGRITY, signature[:])
    put_u16(buffer[2:], u16(length^ - STUN_HEADER + 8))
    checksum: [4]byte
    put_u32(checksum[:], hash.crc32(buffer[:length^]) ~ 0x5354554E)
    StunAttribute(buffer, length, ATTRIBUTE_FINGERPRINT, checksum[:])
}

@(private)
StunSendResponse :: proc(rtc: ^WebRtc, to: net.Endpoint, transaction: []byte) {
    buffer: [128]byte
    put_u16(buffer[0:], STUN_SUCCESS)
    put_u32(buffer[4:], STUN_COOKIE)
    copy(buffer[8:20], transaction)
    length: int = STUN_HEADER
    // the address we saw the request come from, xored with the cookie (and the transaction for IPv6)
    value: [20]byte
    size: int
    put_u16(value[2:], u16(to.port) ~ u16(STUN_COOKIE >> 16))
    switch address in to.address {
    case net.IP4_Address:
        value[1] = 1
        for part, i in address {
            value[4 + i] = part ~ buffer[4 + i]
        }
        size = 8
    case net.IP6_Address:
        value[1] = 2
        bytes: [16]byte = transmute([16]byte)address
        for part, i in bytes {
            value[4 + i] = part ~ buffer[4 + i]
        }
        size = 20
    }
    StunAttribute(buffer[:], &length, ATTRIBUTE_XOR_MAPPED, value[:size])
    StunFinish(buffer[:], &length, rtc.password[:])
    rtc.output.send(rtc.output.user, to, buffer[:length])
}

@(private)
StunSendCheck :: proc(rtc: ^WebRtc, to: net.Endpoint) {
    buffer: [640]byte
    put_u16(buffer[0:], STUN_REQUEST)
    put_u32(buffer[4:], STUN_COOKIE)
    copy(buffer[8:20], rtc.transaction[:])
    length: int = STUN_HEADER
    username: [513]byte
    used: int = copy(username[:], rtc.remote_ufrag[:rtc.remote_ufrag_length])
    username[used] = ':'
    used += 1
    used += copy(username[used:], rtc.ufrag[:])
    StunAttribute(buffer[:], &length, ATTRIBUTE_USERNAME, username[:used])
    priority: [4]byte
    put_u32(priority[:], 0x6E7F00FF)
    StunAttribute(buffer[:], &length, ATTRIBUTE_PRIORITY, priority[:])
    tiebreaker: [8]byte
    copy(tiebreaker[:], rtc.transaction[:8])
    StunAttribute(buffer[:], &length, ATTRIBUTE_ICE_CONTROLLED, tiebreaker[:])
    StunFinish(buffer[:], &length, rtc.remote_password[:rtc.remote_password_length])
    rtc.output.send(rtc.output.user, to, buffer[:length])
}

// ---------------------------------------------------------------------------------------------------------------- big endian

@(private)
get_u16 :: proc(data: []byte) -> u16 {
    return u16(data[0]) << 8 | u16(data[1])
}

@(private)
get_u24 :: proc(data: []byte) -> int {
    return int(data[0]) << 16 | int(data[1]) << 8 | int(data[2])
}

@(private)
get_u32 :: proc(data: []byte) -> u32 {
    return u32(data[0]) << 24 | u32(data[1]) << 16 | u32(data[2]) << 8 | u32(data[3])
}

@(private)
put_u16 :: proc(data: []byte, value: u16) {
    data[0], data[1] = byte(value >> 8), byte(value)
}

@(private)
put_u24 :: proc(data: []byte, value: int) {
    data[0], data[1], data[2] = byte(value >> 16), byte(value >> 8), byte(value)
}

@(private)
put_u32 :: proc(data: []byte, value: u32) {
    data[0], data[1], data[2], data[3] = byte(value >> 24), byte(value >> 16), byte(value >> 8), byte(value)
}

// ============================================================ tests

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
